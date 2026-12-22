# FastChat for iPhone and iPad

The same core as the desktop FastChat (the C++ in `src/core`: providers, the chat
engine, storage, remote sessions), under UIKit screens written in Swift.

## Building

With Xcode, CMake 3.24+, Ninja and xcodegen (`brew install cmake ninja xcodegen`):

    cd ios && xcodegen          # writes FastChat.xcodeproj

Then open `ios/FastChat.xcodeproj` and run. Each build first brings the core up to
date for the SDK in use (`ios/build-core.sh`, a CMake build of the repository's
`CMakeLists.txt` for iOS, which makes `ios/build/lib/<sdk>/libFastChatCore.a`). Run
`xcodegen` again after adding or removing files.

## What it has

- Chats with every provider the desktop has except the coding agents (Claude
  Code, Codex, Freebuff, Antigravity), which are programs a phone cannot run;
  their conversations on your computers can still be reached through remote
  sessions. The ChatGPT plan
  provider is left out for now: its sign-in waits for the browser on the device's
  own address, not yet done here.
- The conversations list, pinned first. VoiceOver actions on each: Rename,
  Pin, Delete (also swipe actions and a context menu).
- Attachments: photos (the library or the camera, sent as JPEG), files from
  Files (images, PDFs and text files; small other files go in as text), or the
  clipboard. Each shows above the message box, with a Remove action; Edit and
  send again brings a message's attachments back.
- Each conversation's own settings (the Conversation menu): model, instructions,
  reasoning effort, temperature, longest response, web search, sounds, sound pack,
  speech, and reading responses; each follows the general setting unless set.
- Sounds and speech as on the desktop: each event's sound (the built-in tones,
  or a sound pack imported from a zip in Files) and spoken words (Settings >
  Events), and responses read when they finish or while they stream. Speech goes
  to VoiceOver (queued after what it is saying) or the system's own voices.
  Sounds play beside VoiceOver and other audio, with the ring switch on silent too.
- A conversation's messages, with VoiceOver actions on each: Copy, Open (the
  whole text to read by line, select and share), Show thinking, Copy the code
  blocks, Edit and send again, Regenerate, Details (model, tokens, cost, an
  error's details), Share, Delete, and Delete this and everything after it.
  Rotors move between your messages, responses and errors. The two-finger double
  tap (magic tap) sends, or stops a response. A finished response is read by
  VoiceOver (Settings).
- The app icon is drawn by `ios/scripts/make-icon.py` (Pillow); replace
  `AppIcon.png` with other artwork of the same size whenever there is some.
- Remote sessions: sign in with the Brynify account your computers use, choose a
  computer (yours, or one another account shares with you, shown with whose it
  is), then one of its conversations, or start a new one there (a chat, code in
  a folder there, or computer use, with any of its models). Rename, pin and
  delete its conversations from the list. A conversation opens as an ordinary
  one: the messages, the response streaming in, sending with attachments (as if
  typed there), stopping, long messages brought over whole, approvals, questions
  and plans to answer (closed when answered on the computer), and changes made
  there: the model, reasoning effort, permission mode, its own settings,
  renaming, pinning, regenerating, compacting, editing and resending, deleting
  messages, clearing, and the provider's account details. A computer shared to
  watch only shows its conversations without the message box or changes. The
  phone only reaches computers; it shares nothing of its own.

## TestFlight

`ios/testflight.sh` archives the app, exports it for the App Store and uploads it
to TestFlight with the App Store Connect API key FastPlay uses; internal testers
get each build once Apple has processed it. `--public` also gives it to the
public testers (the group "Public", made with a public link the first time, and
Apple's beta review), with the last commit's message as What to Test;
`--no-upload` stops after the export. The version is `APP_VERSION` in
`src/version.h`; the build number is the count of commits.

Signing is by hand: the "FastChat App Store CI" profile (bundle ID
`me.masonasons.fastchat`), and the iPhone Distribution certificate in this Mac's
keychain (`SIGN_IDENTITY="Apple Distribution"` for the Apple Distribution
certificates the profile also takes, as GitHub's FastPlay builds use).

## How it is put together

- `FastChat/Bridge`: the core's Objective-C++ face for Swift. `FCCore` (settings,
  providers, models, the conversations list), `FCChatSession` (one conversation on
  the phone: the desktop's conversation window without its window), `FCRemote`
  and `FCRemoteSession` (remote sessions), `FCPrompt` (approvals, questions and
  plans). A screen shows any `FCConversationSource`, on the phone or not.
- `FastChat/Controllers`: the screens.
- `src/core/platform/http_apple.mm`, `paths_ios.mm`, `process_none.cpp`,
  `speech_voiceover_ios.mm`: the core's iOS side: HTTP through NSURLSession, the
  app's folders, no programs to run, and speech through VoiceOver.

## Tests

`FastChatUITests` drives the app as VoiceOver sees it, against
`tests/mock_server.py` on port 8765 (`python3 tests/mock_server.py 8765`):

    xcodebuild -project FastChat.xcodeproj -scheme FastChat \
        -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test

A debug build launched with `FASTCHAT_TEST_SERVER` set starts afresh, with that
server as its one provider; `FASTCHAT_TEST_ATTACHMENT` attaches a picture to a
new conversation. The remote sessions test needs a local Brynify server
(`tests/brynify_local.py`) and a desktop FastChat sharing a conversation called
"Desk test chat" from a computer called "Test Mac", whose model is the mock;
pass the server with `TEST_RUNNER_FC_BRYNIFY_URL` and `TEST_RUNNER_FC_BRYNIFY_KEY`
(they are skipped without them). The watch-only test also needs Test Mac shared
with the server's account `other` to watch only.
