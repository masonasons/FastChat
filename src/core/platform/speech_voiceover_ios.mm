// iOS: speech through VoiceOver, where Prism would speak through a screen
// reader on the desktop. Its one "backend" posts VoiceOver announcements,
// queued behind what VoiceOver is saying unless they interrupt. Without
// VoiceOver running it says nothing (the system voices are the other engine).

#include "core/speech.h"

#import <UIKit/UIKit.h>

namespace {

class VoiceOverSpeech : public SpeechBackend {
public:
    bool Speak(const std::string& text, bool interrupt) override {
        NSString* s = [[NSString alloc] initWithBytes:text.data() length:text.size() encoding:NSUTF8StringEncoding];
        if (!s.length) return false;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!UIAccessibilityIsVoiceOverRunning()) return;
            NSAttributedString* a = [[NSAttributedString alloc]
                initWithString:s
                    attributes:@{UIAccessibilitySpeechAttributeQueueAnnouncement: @(!interrupt)}];
            UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, a);
        });
        return true;
    }
    void Stop() override {}
    std::vector<std::string> Voices() override { return {}; }
    bool SetVoice(const std::string&) override { return false; }
    void SetRate(int) override {}
    void SetVolume(int) override {}
    std::string Name() const override { return "VoiceOver"; }
};

}  // namespace

std::unique_ptr<SpeechBackend> CreatePrismBackend(const std::string&) {
    return std::make_unique<VoiceOverSpeech>();
}

std::vector<std::string> ListPrismBackends() {
    return {"VoiceOver"};
}
