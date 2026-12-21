// HTTP through NSURLSession, for iOS (which has no libcurl). Behaves as
// http_curl.cpp does: the body streams to onData unless the status is an
// error, redirects are followed up to five times, and `cancel` is checked
// while waiting.

#include "core/platform.h"
#include "core/util.h"
#include "version.h"

#import <Foundation/Foundation.h>
#include <TargetConditionals.h>

std::string UserAgent() {
#if TARGET_OS_IPHONE
    return std::string(APP_NAME "/" APP_VERSION " (iOS)");
#else
    return std::string(APP_NAME "/" APP_VERSION " (macOS)");
#endif
}

namespace {
const int kMaxRedirects = 5;
}

// One request, run on its session's queue while HttpSend waits.
@interface FCHttpTransfer : NSObject <NSURLSessionDataDelegate>
@end

@implementation FCHttpTransfer {
@public
    const HttpRequest* _request;
    HttpResponse* _response;
    int _redirects;
    BOOL _stoppedByReader;
    dispatch_semaphore_t _done;
}

- (void)URLSession:(NSURLSession*)session
                          task:(NSURLSessionTask*)task
    willPerformHTTPRedirection:(NSHTTPURLResponse*)response
                    newRequest:(NSURLRequest*)request
             completionHandler:(void (^)(NSURLRequest*))completionHandler {
    if (!_request->followRedirects || ++_redirects > kMaxRedirects) {
        completionHandler(nil);  // the redirect itself is the answer
        return;
    }
    completionHandler(request);
}

- (void)URLSession:(NSURLSession*)session
              dataTask:(NSURLSessionDataTask*)dataTask
    didReceiveResponse:(NSURLResponse*)response
     completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
        NSHTTPURLResponse* http = (NSHTTPURLResponse*)response;
        _response->status = static_cast<int>(http.statusCode);
        _response->headers.clear();
        [http.allHeaderFields enumerateKeysAndObjectsUsingBlock:^(id name, id value, BOOL*) {
            if (![name isKindOfClass:[NSString class]] || ![value isKindOfClass:[NSString class]]) return;
            self->_response->headers[ToLower(std::string([(NSString*)name UTF8String]))] = [(NSString*)value UTF8String];
        }];
    }
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession*)session dataTask:(NSURLSessionDataTask*)dataTask didReceiveData:(NSData*)data {
    if (_stoppedByReader) return;
    [data enumerateByteRangesUsingBlock:^(const void* bytes, NSRange range, BOOL* stop) {
        const char* p = static_cast<const char*>(bytes);
        if (self->_request->onData && self->_response->status < 400) {
            if (!self->_request->onData(p, range.length)) {
                self->_stoppedByReader = YES;
                *stop = YES;
                [dataTask cancel];
            }
        } else {
            self->_response->body.append(p, range.length);
        }
    }];
}

- (void)URLSession:(NSURLSession*)session task:(NSURLSessionTask*)task didCompleteWithError:(NSError*)error {
    if (_stoppedByReader) {
        _response->completed = true;
        _response->cancelled = true;
    } else if (!error) {
        _response->completed = true;
    } else if (!(error.code == NSURLErrorCancelled && [error.domain isEqualToString:NSURLErrorDomain])) {
        _response->error = error.localizedDescription.UTF8String ?: "The request failed";
    }
    dispatch_semaphore_signal(_done);
}

@end

HttpResponse HttpSend(const HttpRequest& request) {
    HttpResponse response;
    @autoreleasepool {
        NSURL* url = [NSURL URLWithString:[NSString stringWithUTF8String:request.url.c_str()]];
        if (!url) {
            response.error = "Not a web address: " + request.url;
            return response;
        }
        NSMutableURLRequest* req = [NSMutableURLRequest requestWithURL:url];
        req.HTTPMethod = [NSString stringWithUTF8String:request.method.c_str()];
        [req setValue:[NSString stringWithUTF8String:UserAgent().c_str()] forHTTPHeaderField:@"User-Agent"];
        for (const auto& [name, value] : request.headers) {
            [req setValue:[NSString stringWithUTF8String:value.c_str()]
                forHTTPHeaderField:[NSString stringWithUTF8String:name.c_str()]];
        }
        if (!request.body.empty()) req.HTTPBody = [NSData dataWithBytes:request.body.data() length:request.body.size()];

        NSURLSessionConfiguration* config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        // The longest silence while receiving; the whole request may take longer.
        config.timeoutIntervalForRequest = std::max(request.connectTimeoutMs, request.receiveTimeoutMs) / 1000.0;
        config.timeoutIntervalForResource = 24 * 3600;
        config.URLCache = nil;

        FCHttpTransfer* transfer = [[FCHttpTransfer alloc] init];
        transfer->_request = &request;
        transfer->_response = &response;
        transfer->_done = dispatch_semaphore_create(0);
        NSOperationQueue* queue = [[NSOperationQueue alloc] init];
        queue.maxConcurrentOperationCount = 1;
        NSURLSession* session = [NSURLSession sessionWithConfiguration:config delegate:transfer delegateQueue:queue];
        NSURLSessionDataTask* task = [session dataTaskWithRequest:req];
        [task resume];

        bool cancelled = false;
        while (dispatch_semaphore_wait(transfer->_done, dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC)) != 0) {
            if (!cancelled && request.cancel && request.cancel->load()) {
                cancelled = true;
                [task cancel];
            }
        }
        // The session holds its delegate until it is invalidated.
        [session finishTasksAndInvalidate];
        if (cancelled) {
            response.cancelled = true;
            response.completed = false;
            response.error = "Cancelled";
        }
    }
    return response;
}
