#import "FCBridgeUtil.h"

#include "core/notify.h"
#include "core/speech.h"
#include "core/util.h"

void FCResponseSpeech::Reset() {
    m_text.clear();
    m_reasoning.clear();
    m_spokeFirst = false;
}

void FCResponseSpeech::Stream(const std::string& text, bool reasoning, const ConversationSettings* conv) {
    EffectiveSpeech s = ResolveSpeech(conv);
    if (!s.enabled || s.speakResponses != SpeakResponses::WhileStreaming) return;
    if (reasoning && !s.speakReasoning) return;
    std::string& buffer = reasoning ? m_reasoning : m_text;
    buffer += text;
    // Up to the last sentence end (". ", "! ", "? ", ": " or a line break).
    size_t cut = std::string::npos;
    for (size_t i = 0; i + 1 < buffer.size(); i++) {
        char c = buffer[i];
        char next = buffer[i + 1];
        if (c == '\n' || ((c == '.' || c == '!' || c == '?' || c == ':') && (next == ' ' || next == '\n'))) cut = i + 1;
    }
    if (cut == std::string::npos) return;
    std::string sentence = buffer.substr(0, cut);
    buffer.erase(0, cut);
    // Inside an unfinished code block, wait for its end so it can be handled whole.
    size_t fences = 0;
    for (size_t p = sentence.find("```"); p != std::string::npos; p = sentence.find("```", p + 3)) fences++;
    if (fences % 2 == 1) {
        buffer = sentence + buffer;
        return;
    }
    std::string spoken = PrepareForSpeech(sentence);
    if (Trim(spoken).empty()) return;
    bool interrupt = !m_spokeFirst && s.interrupt;
    m_spokeFirst = true;
    AppSpeech().Speak(spoken, interrupt, s.voice, s.rate);
}

void FCResponseSpeech::Flush(bool reasoning, const ConversationSettings* conv) {
    std::string& buffer = reasoning ? m_reasoning : m_text;
    if (Trim(buffer).empty()) {
        buffer.clear();
        return;
    }
    // Two line breaks: the scan for sentence ends looks one character ahead.
    std::string rest = buffer + "\n\n";
    buffer.clear();
    Stream(rest, reasoning, conv);
    buffer.clear();
}

void FCResponseSpeech::Finished(const Message& m, const ConversationSettings* conv) {
    EffectiveSpeech s = ResolveSpeech(conv);
    if (s.speakResponses == SpeakResponses::WhileStreaming) {
        Flush(true, conv);
        Flush(false, conv);
    } else if (s.speakResponses == SpeakResponses::WhenComplete) {
        bool interrupt = s.interrupt;
        if (s.speakReasoning && !m.reasoning.empty()) {
            SpeakResponseText(m.reasoning, conv, true, interrupt);
            interrupt = false;
        }
        if (!m.content.empty()) SpeakResponseText(m.content, conv, true, interrupt);
    }
    Reset();
}
