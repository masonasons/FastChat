// Where FastChat keeps things on an iPhone: settings and the database in the
// app's Application Support folder (backed up with the phone, not shown in the
// Files app), and its Documents folder as "home".

#include "core/platform.h"

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

namespace {

std::string Utf8(NSString* s) {
    return s ? std::string(s.UTF8String) : std::string();
}

std::string SystemFolder(NSSearchPathDirectory which) {
    NSURL* url = [NSFileManager.defaultManager URLsForDirectory:which inDomains:NSUserDomainMask].firstObject;
    return Utf8(url.path);
}

}  // namespace

std::string GetExecutableDir() {
    return Utf8(NSBundle.mainBundle.bundlePath);
}

std::string GetHomeDir() {
    return SystemFolder(NSDocumentDirectory);
}

std::string GetDataDir() {
    static std::string dir = []() {
        std::string d = SystemFolder(NSApplicationSupportDirectory) + "/FastChat";
        [NSFileManager.defaultManager createDirectoryAtPath:[NSString stringWithUTF8String:d.c_str()]
                                withIntermediateDirectories:YES
                                                 attributes:nil
                                                      error:nil];
        return d;
    }();
    return dir;
}

std::string JoinPath(const std::string& a, const std::string& b) {
    if (a.empty()) return b;
    if (a.back() == '/') return a + b;
    return a + "/" + b;
}

void OpenWithSystem(const std::string& path) {
    NSString* s = [NSString stringWithUTF8String:path.c_str()];
    NSURL* url = [s containsString:@"://"] ? [NSURL URLWithString:s] : [NSURL fileURLWithPath:s];
    if (!url) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
    });
}
