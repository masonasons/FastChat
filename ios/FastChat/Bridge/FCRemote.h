// Remote sessions: FastChat on your computers, and on computers other Brynify
// accounts share with you, reached through Brynify (src/core/brynify.h,
// src/core/remote.h). The phone only reaches them; it shares no conversations
// of its own.

#import <Foundation/Foundation.h>

#import "FCChatSession.h"
#import "FCCore.h"

NS_ASSUME_NONNULL_BEGIN

@interface FCDevice : NSObject
@property (nonatomic, readonly) NSString* identifier;
@property (nonatomic, readonly) NSString* name;
@property (nonatomic, readonly) NSString* platform;   // "Windows", "Mac", "Linux" ("" if unknown)
@property (nonatomic, readonly) BOOL online;
@property (nonatomic, readonly) NSString* lastSeen;   // "5 minutes ago" ("" if unknown)
// Shared with you by another account: whose it is, and how far you may go.
@property (nonatomic, readonly) BOOL shared;
@property (nonatomic, readonly) NSString* owner;      // "" for your own
@property (nonatomic, readonly) BOOL watchOnly;
@end

@interface FCRemoteConversation : NSObject
@property (nonatomic, readonly) int64_t identifier;
@property (nonatomic, readonly) NSString* title;
@property (nonatomic, readonly) BOOL hasTitle;
@property (nonatomic, readonly) NSString* typeName;   // "Chat", "Code", "Computer use"
@property (nonatomic, readonly) NSString* model;
@property (nonatomic, readonly) BOOL pinned;
@property (nonatomic, readonly) BOOL busy;            // responding
@property (nonatomic, readonly) BOOL waiting;         // waiting for an answer (an approval, a question)
@property (nonatomic, readonly) NSString* updated;    // "5 minutes ago"
@property (nonatomic, readonly) NSInteger messageCount;
@end

// One of a computer's providers, for choosing a model there.
@interface FCRemoteProvider : NSObject
@property (nonatomic, readonly) NSString* identifier;
@property (nonatomic, readonly) NSString* name;
@property (nonatomic, readonly) NSString* defaultModel;  // its default model's name ("" if none)
@end

@interface FCRemote : NSObject

@property (class, nonatomic, readonly) BOOL signedIn;
@property (class, nonatomic, readonly) NSString* username;
// Where to make an account.
@property (class, nonatomic, readonly) NSString* registerUrl;

+ (void)signInAs:(NSString*)user password:(NSString*)password completion:(void (^)(NSString* _Nullable error))completion;
+ (void)signOut;

// Your computers and those shared with you, online ones first. `signedOut`:
// the sign-in has ended (sign in again).
+ (void)devicesWithCompletion:(void (^)(NSArray<FCDevice*>* devices, NSString* _Nullable error, BOOL signedOut))completion;
// Takes one of the account's own computers off it, and signs FastChat out there.
+ (void)removeDevice:(NSString*)deviceId completion:(void (^)(NSString* _Nullable error))completion;
+ (void)conversationsOn:(FCDevice*)device
             completion:(void (^)(NSArray<FCRemoteConversation*>* conversations, NSString* _Nullable error))completion;

// A computer's providers, its default model ("Claude Opus 5.5 on Anthropic")
// and where its code conversations start ("" if nowhere).
+ (void)providersOn:(FCDevice*)device
         completion:(void (^)(NSArray<FCRemoteProvider*>* providers, NSString* defaultModel, NSString* codeFolder,
                              NSString* _Nullable error))completion;
// A provider's models there.
+ (void)modelsOn:(FCDevice*)device
        provider:(NSString*)providerId
      completion:(void (^)(NSArray<FCModel*>* models, NSString* _Nullable error))completion;
// A new conversation there: type "chat", "code" (in `folder` there) or
// "computer"; empty provider for its default model. Gives its id.
+ (void)newConversationOn:(FCDevice*)device
                     type:(NSString*)type
                    title:(NSString*)title
                   folder:(NSString*)folder
                 provider:(NSString*)providerId
                    model:(NSString*)model
               completion:(void (^)(int64_t conversation, NSString* _Nullable error))completion;
+ (void)renameConversation:(int64_t)conversation
                        on:(FCDevice*)device
                        to:(NSString*)title
                completion:(void (^)(NSString* _Nullable error))completion;
+ (void)setConversation:(int64_t)conversation
                     on:(FCDevice*)device
                 pinned:(BOOL)pinned
             completion:(void (^)(NSString* _Nullable error))completion;
+ (void)deleteConversation:(int64_t)conversation
                        on:(FCDevice*)device
                completion:(void (^)(NSString* _Nullable error))completion;

@end

// A mode a conversation there can work in ("Ask before running commands"...).
@interface FCRemoteChoice : NSObject
@property (nonatomic, readonly) NSString* key;
@property (nonatomic, readonly) NSString* label;
@end

// A conversation on another computer, as it is there: its messages, the
// response streaming in, approvals and questions waiting. What you send goes
// there as if typed there, and changes to it are made there.
@interface FCRemoteSession : NSObject <FCConversationSource>
- (instancetype)initWithDevice:(FCDevice*)device conversation:(int64_t)conversationId title:(NSString*)title;
@property (nonatomic, readonly) FCDevice* device;
@property (nonatomic, readonly) NSString* deviceName;
@property (nonatomic, readonly) int64_t conversationIdentifier;
// Watch only (a computer shared so): nothing can be sent or changed.
@property (nonatomic, readonly) BOOL watchOnly;
// Starts watching it (again, after close).
- (void)start;

// What it is set to there (known once the first watch has come back).
@property (nonatomic, readonly) BOOL hasDetails;
@property (nonatomic, readonly) BOOL pinned;
@property (nonatomic, readonly) NSString* providerIdentifier;  // "" its computer's default
@property (nonatomic, readonly) NSString* modelIdentifier;
@property (nonatomic, readonly) NSString* reasoningEffort;     // "" default
@property (nonatomic, readonly) NSArray<NSString*>* effortChoices;
@property (nonatomic, readonly) NSString* effortDefault;       // the default's name there
@property (nonatomic, readonly) NSString* permission;          // its permission mode's key
@property (nonatomic, readonly) NSArray<FCRemoteChoice*>* permissions;
@property (nonatomic, readonly, nullable) NSString* systemPrompt;  // nil: the general one there
@property (nonatomic, readonly) NSString* defaultSystemPrompt;
@property (nonatomic, readonly, nullable) NSNumber* temperature;
@property (nonatomic, readonly, nullable) NSNumber* maxTokens;
@property (nonatomic, readonly, nullable) NSNumber* webTools;
@property (nonatomic, readonly) BOOL defaultWebTools;

// Changes there. Keys: "title", "pinned", "provider" + "model", "effort",
// "permission", "system_prompt", "temperature", "max_tokens", "web_tools"
// (NSNull for the default).
- (void)change:(NSDictionary<NSString*, id>*)changes completion:(void (^)(NSString* _Nullable error))completion;
// "delete", "delete_after", "truncate_from" (edit and resend), "regenerate_from"
// (with a message), "regenerate", "compact", "clear".
- (void)edit:(NSString*)op
     message:(nullable FCMessage*)message
  completion:(void (^)(NSString* _Nullable error))completion;
// Sent there with files, each sent ahead a piece at a time.
- (void)sendText:(NSString*)text attachments:(NSArray<FCAttachment*>*)attachments;
// The provider's account and credits there: a title and the details.
- (void)accountWithCompletion:(void (^)(NSString* _Nullable title, NSString* _Nullable text, NSString* _Nullable error))completion;
@end

NS_ASSUME_NONNULL_END
