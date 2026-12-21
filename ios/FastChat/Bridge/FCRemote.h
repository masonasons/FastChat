// Remote sessions: FastChat on your computers, reached through the Brynify
// account they are signed in to (src/core/brynify.h, src/core/remote.h). The
// phone only reaches them; it shares no conversations of its own.

#import <Foundation/Foundation.h>

#import "FCChatSession.h"

NS_ASSUME_NONNULL_BEGIN

@interface FCDevice : NSObject
@property (nonatomic, readonly) NSString* identifier;
@property (nonatomic, readonly) NSString* name;
@property (nonatomic, readonly) NSString* platform;   // "Windows", "Mac", "Linux" ("" if unknown)
@property (nonatomic, readonly) BOOL online;
@property (nonatomic, readonly) NSString* lastSeen;   // "5 minutes ago" ("" if unknown)
@end

@interface FCRemoteConversation : NSObject
@property (nonatomic, readonly) int64_t identifier;
@property (nonatomic, readonly) NSString* title;
@property (nonatomic, readonly) NSString* typeName;   // "Chat", "Code", "Computer use"
@property (nonatomic, readonly) NSString* model;
@property (nonatomic, readonly) BOOL pinned;
@property (nonatomic, readonly) BOOL busy;            // responding
@property (nonatomic, readonly) BOOL waiting;         // waiting for an answer (an approval, a question)
@property (nonatomic, readonly) NSString* updated;    // "5 minutes ago"
@property (nonatomic, readonly) NSInteger messageCount;
@end

@interface FCRemote : NSObject

@property (class, nonatomic, readonly) BOOL signedIn;
@property (class, nonatomic, readonly) NSString* username;
// Where to make an account.
@property (class, nonatomic, readonly) NSString* registerUrl;

+ (void)signInAs:(NSString*)user password:(NSString*)password completion:(void (^)(NSString* _Nullable error))completion;
+ (void)signOut;

// The account's computers, online ones first. `signedOut`: the sign-in has
// ended (sign in again).
+ (void)devicesWithCompletion:(void (^)(NSArray<FCDevice*>* devices, NSString* _Nullable error, BOOL signedOut))completion;
+ (void)conversationsOn:(NSString*)deviceId
             completion:(void (^)(NSArray<FCRemoteConversation*>* conversations, NSString* _Nullable error))completion;

@end

// A conversation on another computer, as it is there: its messages, the
// response streaming in, approvals and questions waiting. What you send goes
// there as if typed there.
@interface FCRemoteSession : NSObject <FCConversationSource>
- (instancetype)initWithDevice:(NSString*)deviceId
                    deviceName:(NSString*)deviceName
                  conversation:(int64_t)conversationId
                         title:(NSString*)title;
@property (nonatomic, readonly) NSString* deviceName;
// Starts watching it (again, after close).
- (void)start;
@end

NS_ASSUME_NONNULL_END
