// FastChat's core as Swift sees it: settings, providers, models and the list of
// conversations. One open conversation is an FCChatSession. Everything here is
// called on the main thread; the slow calls take a completion, called on the
// main thread too.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// A kind of service FastChat can talk to ("OpenAI", "OpenRouter"...).
@interface FCProviderKind : NSObject
@property (nonatomic, readonly) NSString* key;
@property (nonatomic, readonly) NSString* name;
@property (nonatomic, readonly) NSString* summary;
@property (nonatomic, readonly) NSString* defaultBaseUrl;
@property (nonatomic, readonly) NSString* keyPageUrl;   // where to get a key ("" if none)
@property (nonatomic, readonly) BOOL needsApiKey;
@end

// A provider the user added: a kind, with its key.
@interface FCProvider : NSObject <NSCopying>
@property (nonatomic, copy) NSString* identifier;      // "" for a new one
@property (nonatomic, copy) NSString* kind;
@property (nonatomic, copy) NSString* name;
@property (nonatomic, copy) NSString* baseUrl;         // "" for the kind's own
@property (nonatomic, copy) NSString* apiKey;
@property (nonatomic, copy) NSString* defaultModel;
@property (nonatomic) BOOL enabled;
@property (nonatomic, readonly) NSString* kindName;
@end

@interface FCModel : NSObject
@property (nonatomic, readonly) NSString* identifier;
@property (nonatomic, readonly) NSString* name;
@property (nonatomic, readonly) NSString* summary;      // "1M context, $4/$20"
@property (nonatomic, readonly) BOOL free;
@end

@interface FCConversation : NSObject
@property (nonatomic, readonly) int64_t identifier;
@property (nonatomic, readonly) NSString* title;        // "Untitled chat" when it has none
@property (nonatomic, readonly) BOOL hasTitle;
@property (nonatomic, readonly) BOOL pinned;
@property (nonatomic, readonly) NSDate* updated;
@property (nonatomic, readonly) NSInteger messageCount;
@property (nonatomic, readonly) double totalCost;       // dollars; 0 when none
@property (nonatomic, readonly) NSString* updatedText;  // "5 minutes ago"
@property (nonatomic, readonly) BOOL isChat;            // false: a desktop code or computer use conversation
@end

@interface FCCore : NSObject

// Opens the settings and the database. False, with the reason, if it cannot.
+ (BOOL)startWithError:(NSString* _Nullable* _Nullable)error NS_SWIFT_NAME(start(withError:));

// Providers
+ (NSArray<FCProviderKind*>*)providerKinds;  // those a phone can use
+ (nullable FCProviderKind*)providerKindForKey:(NSString*)key;
+ (NSArray<FCProvider*>*)providers;
+ (nullable FCProvider*)providerWithIdentifier:(NSString*)identifier;
// Adds it (fills in its identifier) or updates it.
+ (void)saveProvider:(FCProvider*)provider NS_SWIFT_NAME(save(_:));
+ (void)deleteProviderWithIdentifier:(NSString*)identifier;
+ (nullable NSString*)defaultProviderIdentifier;
+ (NSString*)defaultModel;
+ (void)setDefaultProvider:(nullable NSString*)identifier model:(NSString*)model;
// "Claude Opus 5.5" for a model id, from what the provider listed.
+ (NSString*)modelDisplayNameForProvider:(NSString*)providerId model:(NSString*)model;

// The provider's models: from the cache unless `refresh` (or there is none).
+ (void)modelsForProvider:(NSString*)providerId
                  refresh:(BOOL)refresh
               completion:(void (^)(NSArray<FCModel*>* models, NSString* _Nullable error))completion;
// Ask the model to say hello, to check the key and address.
+ (void)testProvider:(FCProvider*)provider
               model:(NSString*)model
          completion:(void (^)(NSString* _Nullable reply, NSString* _Nullable error))completion;

// General settings
@property (class, nonatomic, copy) NSString* chatSystemPrompt;
@property (class, nonatomic) BOOL webTools;
@property (class, nonatomic) BOOL autoTitle;
@property (class, nonatomic) BOOL confirmDeletes;
// Responses read by VoiceOver when they complete.
@property (class, nonatomic) BOOL speakResponses;

// Sounds
@property (class, nonatomic) BOOL soundsEnabled;
@property (class, nonatomic) NSInteger soundVolume;            // 0-100
@property (class, nonatomic, copy) NSString* soundPack;        // "" for the built-in tones
+ (NSArray<NSString*>*)soundPacks;
// Adds a sound pack from a zip of sound files (named after the zip, or the
// one folder in it). Its name, or nil with the reason.
+ (nullable NSString*)importSoundPack:(NSString*)zipPath error:(NSString* _Nullable* _Nullable)error;

// Speech: what is said, and how. Responses go to VoiceOver ("prism" engine) or
// to the system's own voices ("system").
@property (class, nonatomic) BOOL speechEnabled;
@property (class, nonatomic, copy) NSString* speechEngine;     // "prism" (VoiceOver) or "system"
@property (class, nonatomic, copy) NSString* speechVoice;      // "" for the default (system voices)
@property (class, nonatomic) NSInteger speechRate;             // 0-100 (system voices)
+ (NSArray<NSString*>*)systemVoices;
// 0 off, 1 when complete, 2 while streaming.
@property (class, nonatomic) NSInteger speakResponsesMode;
@property (class, nonatomic) BOOL speakReasoning;
@property (class, nonatomic) BOOL speakToolCalls;
@property (class, nonatomic) BOOL speechInterrupts;
+ (void)speakSample;

// Events: each has a sound and spoken words, on or off.
+ (NSArray<NSString*>*)eventKeys;
+ (NSString*)eventLabel:(NSString*)key;
+ (BOOL)eventSound:(NSString*)key;
+ (BOOL)eventSpeaks:(NSString*)key;
+ (NSString*)eventSpeechText:(NSString*)key;
+ (void)setEvent:(NSString*)key sound:(BOOL)sound speaks:(BOOL)speaks text:(NSString*)text;
+ (void)previewEventSound:(NSString*)key;

// Conversations, pinned first, then the latest.
+ (NSArray<FCConversation*>*)conversations;
+ (nullable FCConversation*)createConversation;
+ (BOOL)deleteConversation:(int64_t)identifier;
+ (BOOL)renameConversation:(int64_t)identifier to:(NSString*)title;
+ (BOOL)setConversation:(int64_t)identifier pinned:(BOOL)pinned;

+ (NSString*)version;

// Tests (debug builds): starts afresh, with one provider, the OpenAI-style mock
// at `serverUrl` (tests/mock_server.py), and no web tools.
+ (void)setUpForTestsWithServer:(NSString*)serverUrl NS_SWIFT_NAME(setUpForTests(withServer:));

@end

NS_ASSUME_NONNULL_END
