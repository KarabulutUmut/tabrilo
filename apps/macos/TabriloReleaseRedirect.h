#import <Foundation/Foundation.h>

// Sparkle has already accepted the signed enclosure. Permit its one GitHub
// storage hop only on the archive transfer, never on a feed or a later hop.
NS_INLINE BOOL TabriloAllowsReleaseRedirect(NSURL *original, NSURL *current, NSURL *next)
{
    NSString *source = original.absoluteString, *hop = current.absoluteString;
    if (!source || !hop || !next || ![source isEqualToString:hop]) return NO;
    NSURLComponents *from = [NSURLComponents componentsWithURL:current resolvingAgainstBaseURL:NO];
    NSURLComponents *to = [NSURLComponents componentsWithURL:next resolvingAgainstBaseURL:NO];
    if (![from.scheme isEqualToString:@"https"] || ![from.host isEqualToString:@"github.com"]
        || from.port || from.user || from.password || from.fragment || from.query
        || ![from.percentEncodedPath hasPrefix:@"/KarabulutUmut/tabrilo/releases/download/"]) return NO;
    if (![to.scheme isEqualToString:@"https"] || ![to.host isEqualToString:@"release-assets.githubusercontent.com"]
        || to.port || to.user || to.password || to.fragment) return NO;
    return [to.percentEncodedPath rangeOfString:@"^/github-production-release-asset/1459015439/[A-Za-z0-9-]+$"
                                        options:NSRegularExpressionSearch].location != NSNotFound;
}
