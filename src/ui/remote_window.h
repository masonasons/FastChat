#pragma once

// Remote sessions (File > Remote sessions, Ctrl+Shift+D): signing in to a
// Brynify account, whether this computer's conversations are shared with the
// account's other computers, and those computers' conversations, to open and
// work with from here.

class MainFrame;

void ShowRemoteWindow(MainFrame* main);
// Closes it and every conversation from another computer (FastChat is closing).
void CloseRemoteWindows();
