// One open conversation: its messages, sending, the response streaming in, and
// what can be done to a message. The phone's counterpart of the desktop's
// conversation window (src/ui/conversation_frame.cpp), without its windows.
// Main thread only; the delegate is told on the main thread.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, FCMessageKind) {
    FCMessageKindUser,
    FCMessageKindAssistant,
    FCMessageKindTool,
    FCMessageKindError,
    FCMessageKindNote,
    FCMessageKindSummary,   // a compaction: stands for the earlier messages
};

// A message as a row of the list.
@interface FCMessage : NSObject
@property (nonatomic, readonly) int64_t identifier;
@property (nonatomic, readonly) FCMessageKind kind;
@property (nonatomic, readonly) NSString* speaker;    // "You", the model's name, "Tool", "Error"...
@property (nonatomic, readonly) NSString* text;       // the whole text (a tool: what it did, then its result)
@property (nonatomic, readonly) NSString* reasoning;  // the model's thinking ("" if none)
@property (nonatomic, readonly) NSString* summary;    // one line, for the row ("You: hello")
@property (nonatomic, readonly) NSString* timeText;   // "2 minutes ago" ("" if unknown)
@property (nonatomic, readonly) NSString* details;    // model, tokens, cost, time; an error's details
@property (nonatomic, readonly) BOOL stopped;         // a response stopped before it finished
@property (nonatomic, readonly) NSInteger codeBlockCount;
@property (nonatomic, readonly) NSString* codeBlocks;  // their code, one after another
@property (nonatomic, readonly) BOOL cut;              // from another computer, cut short: fullMessage brings the rest
@property (nonatomic, readonly) NSInteger attachmentCount;
@end

typedef NS_ENUM(NSInteger, FCOutcome) { FCOutcomeDone, FCOutcomeStopped, FCOutcomeFailed };

// A file to send with a message: images and PDFs go as themselves, text files
// into its text, small other files as base64.
@interface FCAttachment : NSObject
// Nil, with the reason, when it cannot go with a message (too large...).
+ (nullable instancetype)attachmentWithName:(NSString*)name data:(NSData*)data error:(NSString* _Nullable* _Nullable)error;
@property (nonatomic, readonly) NSString* name;
@property (nonatomic, readonly) NSString* summary;   // "photo.jpg, 120 KB image"
@property (nonatomic, readonly) BOOL isImage;
@end

@class FCChatSession;

@protocol FCChatSessionDelegate;

// Something the model (or, for a remote conversation, the other computer)
// waits on the user for: an approval, questions with choices, or a plan.
typedef NS_ENUM(NSInteger, FCPromptKind) {
    FCPromptKindApprove,     // yes or no (and maybe yes to everything)
    FCPromptKindQuestions,   // questions, each with options
    FCPromptKindPlan,        // a plan to start on, or keep planning
};

@interface FCQuestion : NSObject
@property (nonatomic, readonly) NSString* header;
@property (nonatomic, readonly) NSString* question;
@property (nonatomic, readonly) NSArray<NSString*>* options;              // labels
@property (nonatomic, readonly) NSArray<NSString*>* optionDescriptions;
@property (nonatomic, readonly) BOOL multiSelect;
@end

@interface FCPrompt : NSObject
@property (nonatomic, readonly) NSString* identifier;
@property (nonatomic, readonly) FCPromptKind kind;
@property (nonatomic, readonly) NSString* title;      // "Run command"
@property (nonatomic, readonly) NSString* question;   // "Run this command?"
@property (nonatomic, readonly) NSString* what;       // the command, or what it wants to do
@property (nonatomic, readonly) NSString* yesLabel;
@property (nonatomic, readonly) NSString* noLabel;
@property (nonatomic, readonly) NSString* allLabel;   // a third choice ("" if none): yes, and for the rest too
@property (nonatomic, readonly) NSString* asker;      // who asks (questions, plans)
@property (nonatomic, readonly) NSString* plan;
@property (nonatomic, readonly) BOOL codex;           // a Codex plan (no "accepting edits" choice)
@property (nonatomic, readonly) NSArray<FCQuestion*>* questions;
@end

// An answer to a prompt.
@interface FCPromptAnswer : NSObject
@property (nonatomic) BOOL allow;                 // approve: yes
@property (nonatomic) BOOL all;                   // approve: the third choice
@property (nonatomic) BOOL answered;              // questions: answered at all
@property (nonatomic, copy) NSArray<NSString*>* answers;  // questions: one per question
@property (nonatomic) BOOL start;                 // plan: start on it
@property (nonatomic, copy) NSString* mode;       // plan: "acceptEdits", "default" or ""
@property (nonatomic, copy) NSString* feedback;   // plan: what to change
@end

// What a conversation screen shows and does, whether the conversation is on
// this phone (FCChatSession) or on another computer (FCRemoteSession).
@protocol FCConversationSource <NSObject>
@property (nonatomic, weak, nullable) id<FCChatSessionDelegate> delegate;
@property (nonatomic, readonly) NSString* title;
@property (nonatomic, readonly) BOOL hasTitle;
@property (nonatomic, readonly) NSArray<FCMessage*>* messages;  // the rows
@property (nonatomic, readonly) BOOL running;
@property (nonatomic, readonly) NSString* status;
@property (nonatomic, readonly) NSString* streamText;
@property (nonatomic, readonly) NSString* streamReasoning;
@property (nonatomic, readonly) NSString* streamSpeaker;   // the model's name while it responds
// The model (name), and why there is none when there is none.
@property (nonatomic, readonly) NSString* modelName;
@property (nonatomic, readonly, nullable) NSString* modelProblem;
// What the desktop's status bar shows: the model, context used, last response, credits.
@property (nonatomic, readonly) NSArray<NSString*>* statusFields;
// Send a message (queued for the model's next step if it is working). A
// remote conversation reports what happened to it through the status.
- (BOOL)send:(NSString*)text error:(NSString* _Nullable* _Nullable)error;
- (void)stop;
// The message with all of its text (a remote one may have come cut short).
- (void)fullMessage:(FCMessage*)message completion:(void (^)(FCMessage* _Nullable full, NSString* _Nullable error))completion;
// The screen is gone: stop (a remote conversation stops watching; a local
// response stops).
- (void)close;
@end

@protocol FCChatSessionDelegate <NSObject>
// The rows changed in some other way than one being added: show them again.
- (void)sessionDidReloadMessages:(id<FCConversationSource>)session;
- (void)session:(id<FCConversationSource>)session didAppendMessageAtIndex:(NSInteger)index;
// The response streaming in (streamText, streamReasoning) changed.
- (void)sessionStreamDidChange:(id<FCConversationSource>)session;
- (void)session:(id<FCConversationSource>)session statusDidChange:(NSString*)status;
// A response ended. `responseText`: what it said ("" if nothing).
- (void)session:(id<FCConversationSource>)session
    didFinishWithOutcome:(FCOutcome)outcome
                   error:(NSString*)error
            responseText:(NSString*)responseText;
- (void)sessionTitleDidChange:(id<FCConversationSource>)session;
// Something waits for the user: call `answer` once (or never, if it is
// answered elsewhere first: then promptWasAnsweredElsewhere comes).
- (void)session:(id<FCConversationSource>)session
     showPrompt:(FCPrompt*)prompt
         answer:(void (^)(FCPromptAnswer* answer))answer;
- (void)session:(id<FCConversationSource>)session promptWasAnsweredElsewhere:(FCPrompt*)prompt;
@end

@interface FCChatSession : NSObject <FCConversationSource>

- (nullable instancetype)initWithConversation:(int64_t)identifier;

@property (nonatomic, readonly) int64_t conversationIdentifier;
@property (nonatomic, readonly) NSString* providerIdentifier;  // "" for the default
@property (nonatomic, readonly) NSString* modelIdentifier;     // "" for the default

// The conversation was opened (or created) on screen: its event.
- (void)openedNew:(BOOL)isNew;
- (BOOL)sendText:(NSString*)text attachments:(NSArray<FCAttachment*>*)attachments error:(NSString* _Nullable* _Nullable)error;
// A message's images, PDFs and files, to send again.
- (NSArray<FCAttachment*>*)attachmentsOfMessage:(FCMessage*)message;

// This conversation's own settings; nil (or "") follows the general one.
@property (nonatomic, copy) NSString* reasoningEffort;          // "" default; "none", "low"... "max"
@property (nonatomic, readonly) NSArray<NSString*>* effortChoices;  // what its model takes
@property (nonatomic, copy, nullable) NSNumber* temperature;    // double
@property (nonatomic, copy, nullable) NSNumber* maxTokens;      // integer
@property (nonatomic, copy, nullable) NSNumber* webTools;       // bool
@property (nonatomic, copy, nullable) NSNumber* soundsEnabled;  // bool
@property (nonatomic, copy, nullable) NSString* soundPack;      // "" none (tones), nil the general one
@property (nonatomic, copy, nullable) NSNumber* speechEnabled;  // bool
@property (nonatomic, copy, nullable) NSNumber* speakResponsesMode;  // 0 off, 1 when complete, 2 while streaming

- (void)regenerate;
- (void)regenerateFromMessage:(FCMessage*)message;
// Delete a message (with its tool call or results), or it and all after it.
- (void)deleteMessage:(FCMessage*)message andAfter:(BOOL)andAfter;
// How many messages deleteMessage would delete.
- (NSInteger)countToDelete:(FCMessage*)message andAfter:(BOOL)andAfter NS_SWIFT_NAME(countToDelete(_:andAfter:));
// Take a message of yours back to edit: it and everything after it go; returns its text.
- (NSString*)takeBackMessage:(FCMessage*)message;
- (void)rename:(NSString*)title;
- (void)clearMessages;

// This conversation's model; empty provider: the default.
- (void)setProvider:(NSString*)providerIdentifier model:(NSString*)model;
// Its own system prompt (nil: the general one).
@property (nonatomic, copy, nullable) NSString* systemPrompt;

@end

NS_ASSUME_NONNULL_END
