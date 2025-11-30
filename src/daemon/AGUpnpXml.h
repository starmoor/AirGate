#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#define AG_UPNP_UDN "uuid:41697247-6174-6549-4744-000000000001"

FOUNDATION_EXPORT NSString *AGExtractXmlTag(NSString *xml, NSString *tag);
FOUNDATION_EXPORT NSString *AGXmlEscape(NSString *s);
FOUNDATION_EXPORT BOOL AGUpnpParseStrictInt(NSString *raw, NSInteger * _Nullable outVal);
FOUNDATION_EXPORT NSString * _Nullable AGUpnpParseStrictProto(NSString *raw);

FOUNDATION_EXPORT NSString *AGUpnpRootDescXml(void);
FOUNDATION_EXPORT NSString *AGUpnpWanIpScpdXml(void);
FOUNDATION_EXPORT NSString *AGUpnpSoapResponseXml(NSString *action, NSString *innerXml);
FOUNDATION_EXPORT NSString *AGUpnpSoapFaultXml(int code, NSString *desc);
FOUNDATION_EXPORT NSString *AGUpnpSpecificEntryXml(uint16_t intPort, NSString *clientIp, BOOL enabled, NSString *desc, NSInteger remSec);
FOUNDATION_EXPORT NSString *AGUpnpGenericEntryXml(uint16_t extPort, NSString *proto, uint16_t intPort, NSString *clientIp, BOOL enabled, NSString *desc, NSInteger remSec);

FOUNDATION_EXPORT NSString *AGUpnpExtractSoapAction(NSArray<NSString *> *headerLines);
FOUNDATION_EXPORT NSArray<NSString *> * _Nullable AGUpnpSsdpReplyTargets(NSString *searchTarget);
FOUNDATION_EXPORT NSData *AGUpnpSsdpNotifyPacket(BOOL alive, NSString *locationUrl, NSString *nt);
FOUNDATION_EXPORT NSData *AGUpnpSsdpSearchReplyPacket(NSString *locationUrl, NSString *target);
FOUNDATION_EXPORT NSData *AGUpnpHttpResponseData(NSString *status, NSString *contentType, NSString *body);
/// Reads an HTTP request from fd with Content-Length validation (0..maxBodyBytes).
/// Returns @{@"method", @"path", @"headers", @"body"} on success, or @{@"error_status", @"error_body"} on HTTP error, or nil on EOF/incomplete.
FOUNDATION_EXPORT NSDictionary * _Nullable AGUpnpReadHttpRequest(int fd, NSUInteger maxHeaderBytes, NSUInteger maxBodyBytes);
FOUNDATION_EXPORT BOOL AGUpnpSendAll(int fd, const void *buf, size_t len);

NS_ASSUME_NONNULL_END
