// Where no programs can be run (iOS): code conversations' commands and the
// coding agents (Claude Code, Codex, Freebuff) report that they are not there.

#include "core/platform.h"

namespace {
const char* kNoPrograms = "Programs cannot be run on this device.";
}

ProcessResult RunShellCommand(const std::string&, const std::string&, unsigned, size_t, const std::atomic<bool>*) {
    ProcessResult r;
    r.error = kNoPrograms;
    return r;
}

std::string FindProgram(const std::string&) {
    return std::string();
}

struct ChildProcess::Impl {};

ChildProcess::ChildProcess() : m_impl(nullptr) {}
ChildProcess::~ChildProcess() = default;
bool ChildProcess::Start(const std::vector<std::string>&, const std::string&,
                         const std::vector<std::pair<std::string, std::string>>&, std::string& error) {
    error = kNoPrograms;
    return false;
}
bool ChildProcess::Write(const std::string&) { return false; }
void ChildProcess::CloseStdin() {}
ChildProcess::Read ChildProcess::ReadLine(std::string&, unsigned) { return Read::End; }
std::string ChildProcess::Stderr() { return std::string(); }
void ChildProcess::Kill() {}
int ChildProcess::Wait(unsigned) { return -1; }

struct PseudoTerminal::Impl {};

PseudoTerminal::PseudoTerminal() : m_impl(nullptr) {}
PseudoTerminal::~PseudoTerminal() = default;
bool PseudoTerminal::Start(const std::vector<std::string>&, const std::string&,
                           const std::vector<std::pair<std::string, std::string>>&, int, int, std::string& error) {
    error = kNoPrograms;
    return false;
}
bool PseudoTerminal::Write(const std::string&) { return false; }
bool PseudoTerminal::Read(std::string&, unsigned) { return false; }
bool PseudoTerminal::Ended() const { return true; }
void PseudoTerminal::Kill() {}
int PseudoTerminal::Pid() const { return -1; }
