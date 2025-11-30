#import "AGUpnpXml.h"
#import <errno.h>
#import <stdlib.h>
#import <sys/socket.h>

NSString *AGExtractXmlTag(NSString *xml, NSString *tag) {
    if (xml.length == 0 || tag.length == 0) return @"";
    NSString *pattern = [NSString stringWithFormat:@"<(?:[A-Za-z0-9_\\-]+:)?%@\\b[^>]*>(.*?)</(?:[A-Za-z0-9_\\-]+:)?%@>", tag, tag];
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern
                                                                        options:NSRegularExpressionCaseInsensitive | NSRegularExpressionDotMatchesLineSeparators
                                                                          error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:xml options:0 range:NSMakeRange(0, xml.length)];
    if (!m || m.numberOfRanges < 2) return @"";
    NSString *val = [xml substringWithRange:[m rangeAtIndex:1]];
    return [val stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

NSString *AGXmlEscape(NSString *s) {
    if (!s) return @"";
    NSMutableString *out = [s mutableCopy];
    [out replaceOccurrencesOfString:@"&" withString:@"&amp;" options:0 range:NSMakeRange(0, out.length)];
    [out replaceOccurrencesOfString:@"<" withString:@"&lt;" options:0 range:NSMakeRange(0, out.length)];
    [out replaceOccurrencesOfString:@">" withString:@"&gt;" options:0 range:NSMakeRange(0, out.length)];
    return out;
}

BOOL AGUpnpParseStrictInt(NSString *raw, NSInteger *outVal) {
    NSString *s = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (s.length == 0) return NO;
    const char *cstr = s.UTF8String;
    if (!cstr || *cstr == '\0') return NO;
    char *end = NULL;
    errno = 0;
    long long v = strtoll(cstr, &end, 10);
    if (errno == ERANGE || end == cstr || *end != '\0') return NO;
    if (v < NSIntegerMin || v > NSIntegerMax) return NO;
    if (outVal) *outVal = (NSInteger)v;
    return YES;
}

NSString *AGUpnpParseStrictProto(NSString *raw) {
    NSString *s = [[raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if ([s isEqualToString:@"tcp"]) return @"tcp";
    if ([s isEqualToString:@"udp"]) return @"udp";
    return nil;
}

NSString *AGUpnpRootDescXml(void) {
    return [NSString stringWithFormat:
            @"<?xml version=\"1.0\"?>\n"
            @"<root xmlns=\"urn:schemas-upnp-org:device-1-0\">\n"
            @"  <specVersion><major>1</major><minor>0</minor></specVersion>\n"
            @"  <device>\n"
            @"    <deviceType>urn:schemas-upnp-org:device:InternetGatewayDevice:1</deviceType>\n"
            @"    <friendlyName>AirGate Gateway</friendlyName>\n"
            @"    <manufacturer>AirGate</manufacturer>\n"
            @"    <modelName>AirGate IGD</modelName>\n"
            @"    <UDN>%s</UDN>\n"
            @"    <deviceList>\n"
            @"      <device>\n"
            @"        <deviceType>urn:schemas-upnp-org:device:WANDevice:1</deviceType>\n"
            @"        <friendlyName>WANDevice</friendlyName>\n"
            @"        <UDN>%s-wan</UDN>\n"
            @"        <deviceList>\n"
            @"          <device>\n"
            @"            <deviceType>urn:schemas-upnp-org:device:WANConnectionDevice:1</deviceType>\n"
            @"            <friendlyName>WANConnectionDevice</friendlyName>\n"
            @"            <UDN>%s-wancd</UDN>\n"
            @"            <serviceList>\n"
            @"              <service>\n"
            @"                <serviceType>urn:schemas-upnp-org:service:WANIPConnection:1</serviceType>\n"
            @"                <serviceId>urn:upnp-org:serviceId:WANIPConn1</serviceId>\n"
            @"                <controlURL>/ctl/IPConn</controlURL>\n"
            @"                <eventSubURL>/evt/IPConn</eventSubURL>\n"
            @"                <SCPDURL>/WANIPCn.xml</SCPDURL>\n"
            @"              </service>\n"
            @"            </serviceList>\n"
            @"          </device>\n"
            @"        </deviceList>\n"
            @"      </device>\n"
            @"    </deviceList>\n"
            @"  </device>\n"
            @"</root>\n", AG_UPNP_UDN, AG_UPNP_UDN, AG_UPNP_UDN];
}

NSString *AGUpnpWanIpScpdXml(void) {
    return @"<?xml version=\"1.0\"?>\n"
           @"<scpd xmlns=\"urn:schemas-upnp-org:service-1-0\">\n"
           @"  <specVersion><major>1</major><minor>0</minor></specVersion>\n"
           @"  <actionList>\n"
           @"    <action><name>GetExternalIPAddress</name><argumentList><argument><name>NewExternalIPAddress</name><direction>out</direction><relatedStateVariable>ExternalIPAddress</relatedStateVariable></argument></argumentList></action>\n"
           @"    <action><name>GetStatusInfo</name><argumentList><argument><name>NewConnectionStatus</name><direction>out</direction><relatedStateVariable>ConnectionStatus</relatedStateVariable></argument><argument><name>NewLastConnectionError</name><direction>out</direction><relatedStateVariable>LastConnectionError</relatedStateVariable></argument><argument><name>NewUptime</name><direction>out</direction><relatedStateVariable>Uptime</relatedStateVariable></argument></argumentList></action>\n"
           @"    <action><name>AddPortMapping</name><argumentList><argument><name>NewRemoteHost</name><direction>in</direction><relatedStateVariable>RemoteHost</relatedStateVariable></argument><argument><name>NewExternalPort</name><direction>in</direction><relatedStateVariable>ExternalPort</relatedStateVariable></argument><argument><name>NewProtocol</name><direction>in</direction><relatedStateVariable>PortMappingProtocol</relatedStateVariable></argument><argument><name>NewInternalPort</name><direction>in</direction><relatedStateVariable>InternalPort</relatedStateVariable></argument><argument><name>NewInternalClient</name><direction>in</direction><relatedStateVariable>InternalClient</relatedStateVariable></argument><argument><name>NewEnabled</name><direction>in</direction><relatedStateVariable>PortMappingEnabled</relatedStateVariable></argument><argument><name>NewPortMappingDescription</name><direction>in</direction><relatedStateVariable>PortMappingDescription</relatedStateVariable></argument><argument><name>NewLeaseDuration</name><direction>in</direction><relatedStateVariable>PortMappingLeaseDuration</relatedStateVariable></argument></argumentList></action>\n"
           @"    <action><name>DeletePortMapping</name><argumentList><argument><name>NewRemoteHost</name><direction>in</direction><relatedStateVariable>RemoteHost</relatedStateVariable></argument><argument><name>NewExternalPort</name><direction>in</direction><relatedStateVariable>ExternalPort</relatedStateVariable></argument><argument><name>NewProtocol</name><direction>in</direction><relatedStateVariable>PortMappingProtocol</relatedStateVariable></argument></argumentList></action>\n"
           @"    <action><name>GetSpecificPortMappingEntry</name><argumentList><argument><name>NewRemoteHost</name><direction>in</direction><relatedStateVariable>RemoteHost</relatedStateVariable></argument><argument><name>NewExternalPort</name><direction>in</direction><relatedStateVariable>ExternalPort</relatedStateVariable></argument><argument><name>NewProtocol</name><direction>in</direction><relatedStateVariable>PortMappingProtocol</relatedStateVariable></argument><argument><name>NewInternalPort</name><direction>out</direction><relatedStateVariable>InternalPort</relatedStateVariable></argument><argument><name>NewInternalClient</name><direction>out</direction><relatedStateVariable>InternalClient</relatedStateVariable></argument><argument><name>NewEnabled</name><direction>out</direction><relatedStateVariable>PortMappingEnabled</relatedStateVariable></argument><argument><name>NewPortMappingDescription</name><direction>out</direction><relatedStateVariable>PortMappingDescription</relatedStateVariable></argument><argument><name>NewLeaseDuration</name><direction>out</direction><relatedStateVariable>PortMappingLeaseDuration</relatedStateVariable></argument></argumentList></action>\n"
           @"    <action><name>GetGenericPortMappingEntry</name><argumentList><argument><name>NewPortMappingIndex</name><direction>in</direction><relatedStateVariable>PortMappingNumberOfEntries</relatedStateVariable></argument><argument><name>NewRemoteHost</name><direction>out</direction><relatedStateVariable>RemoteHost</relatedStateVariable></argument><argument><name>NewExternalPort</name><direction>out</direction><relatedStateVariable>ExternalPort</relatedStateVariable></argument><argument><name>NewProtocol</name><direction>out</direction><relatedStateVariable>PortMappingProtocol</relatedStateVariable></argument><argument><name>NewInternalPort</name><direction>out</direction><relatedStateVariable>InternalPort</relatedStateVariable></argument><argument><name>NewInternalClient</name><direction>out</direction><relatedStateVariable>InternalClient</relatedStateVariable></argument><argument><name>NewEnabled</name><direction>out</direction><relatedStateVariable>PortMappingEnabled</relatedStateVariable></argument><argument><name>NewPortMappingDescription</name><direction>out</direction><relatedStateVariable>PortMappingDescription</relatedStateVariable></argument><argument><name>NewLeaseDuration</name><direction>out</direction><relatedStateVariable>PortMappingLeaseDuration</relatedStateVariable></argument></argumentList></action>\n"
           @"  </actionList>\n"
           @"</scpd>\n";
}

NSString *AGUpnpSoapResponseXml(NSString *action, NSString *innerXml) {
    return [NSString stringWithFormat:
            @"<?xml version=\"1.0\"?>\n"
            @"<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">"
            @"<s:Body><u:%@Response xmlns:u=\"urn:schemas-upnp-org:service:WANIPConnection:1\">%@</u:%@Response></s:Body>"
            @"</s:Envelope>\n", action, innerXml ?: @"", action];
}

NSString *AGUpnpSoapFaultXml(int code, NSString *desc) {
    return [NSString stringWithFormat:
            @"<?xml version=\"1.0\"?>\n"
            @"<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">"
            @"<s:Body><s:Fault><faultcode>s:Client</faultcode><faultstring>UPnPError</faultstring>"
            @"<detail><UPnPError xmlns=\"urn:schemas-upnp-org:control-1-0\"><errorCode>%d</errorCode><errorDescription>%@</errorDescription></UPnPError></detail>"
            @"</s:Fault></s:Body></s:Envelope>\n", code, AGXmlEscape(desc)];
}

NSString *AGUpnpExtractSoapAction(NSArray<NSString *> *headerLines) {
    for (NSString *line in headerLines) {
        if ([[line lowercaseString] hasPrefix:@"soapaction:"]) {
            NSString *val = [[line substringFromIndex:11] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" \t\""]];
            NSRange hash = [val rangeOfString:@"#"];
            return (hash.location != NSNotFound) ? [val substringFromIndex:hash.location + 1] : val;
        }
    }
    return @"";
}

NSArray<NSString *> *AGUpnpSsdpReplyTargets(NSString *st) {
    if ([st isEqualToString:@"ssdp:all"]) {
        return @[
            @"upnp:rootdevice",
            @"urn:schemas-upnp-org:device:InternetGatewayDevice:1",
            @"urn:schemas-upnp-org:service:WANIPConnection:1"
        ];
    }
    if ([st isEqualToString:@"upnp:rootdevice"] ||
        [st isEqualToString:@"urn:schemas-upnp-org:device:InternetGatewayDevice:1"] ||
        [st isEqualToString:@"urn:schemas-upnp-org:device:WANDevice:1"] ||
        [st isEqualToString:@"urn:schemas-upnp-org:device:WANConnectionDevice:1"] ||
        [st isEqualToString:@"urn:schemas-upnp-org:service:WANIPConnection:1"] ||
        [st isEqualToString:@"urn:schemas-upnp-org:service:WANCommonInterfaceConfig:1"] ||
        [st isEqualToString:@AG_UPNP_UDN]) {
        return @[st];
    }
    return nil;
}

NSData *AGUpnpSsdpNotifyPacket(BOOL alive, NSString *locationUrl, NSString *nt) {
    NSString *msg = alive
        ? [NSString stringWithFormat:
           @"NOTIFY * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nCACHE-CONTROL: max-age=1800\r\n"
           @"LOCATION: %@\r\nNT: %@\r\nNTS: ssdp:alive\r\nSERVER: iOS/17 UPnP/1.0 AirGate/0.2\r\n"
           @"USN: %s::%@\r\n\r\n", locationUrl, nt, AG_UPNP_UDN, nt]
        : [NSString stringWithFormat:
           @"NOTIFY * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nNT: %@\r\nNTS: ssdp:byebye\r\n"
           @"USN: %s::%@\r\n\r\n", nt, AG_UPNP_UDN, nt];
    return [msg dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
}

NSData *AGUpnpSsdpSearchReplyPacket(NSString *locationUrl, NSString *target) {
    NSString *usn = [target isEqualToString:@AG_UPNP_UDN]
        ? @AG_UPNP_UDN
        : [NSString stringWithFormat:@"%s::%@", AG_UPNP_UDN, target];
    NSString *resp = [NSString stringWithFormat:
                      @"HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=1800\r\nEXT:\r\n"
                      @"LOCATION: %@\r\nSERVER: iOS/17 UPnP/1.0 AirGate/0.2\r\n"
                      @"ST: %@\r\nUSN: %@\r\n\r\n", locationUrl, target, usn];
    return [resp dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
}

NSData *AGUpnpHttpResponseData(NSString *status, NSString *contentType, NSString *body) {
    NSData *bodyData = [body dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
    NSString *hdr = [NSString stringWithFormat:
                     @"HTTP/1.1 %@\r\nContent-Type: %@\r\nContent-Length: %lu\r\n"
                     @"Connection: close\r\nServer: iOS/17 UPnP/1.0 AirGate/0.2\r\n\r\n",
                     status, contentType, (unsigned long)bodyData.length];
    NSMutableData *out = [[hdr dataUsingEncoding:NSUTF8StringEncoding] mutableCopy] ?: [NSMutableData data];
    if (bodyData.length > 0) [out appendData:bodyData];
    return out;
}

NSString *AGUpnpSpecificEntryXml(uint16_t intPort, NSString *clientIp, BOOL enabled, NSString *desc, NSInteger remSec) {
    return [NSString stringWithFormat:
            @"<NewInternalPort>%u</NewInternalPort><NewInternalClient>%@</NewInternalClient>"
            @"<NewEnabled>%d</NewEnabled><NewPortMappingDescription>%@</NewPortMappingDescription>"
            @"<NewLeaseDuration>%ld</NewLeaseDuration>",
            intPort, clientIp, enabled ? 1 : 0, AGXmlEscape(desc), (long)remSec];
}

NSString *AGUpnpGenericEntryXml(uint16_t extPort, NSString *proto, uint16_t intPort, NSString *clientIp, BOOL enabled, NSString *desc, NSInteger remSec) {
    return [NSString stringWithFormat:
            @"<NewRemoteHost></NewRemoteHost><NewExternalPort>%u</NewExternalPort><NewProtocol>%@</NewProtocol>"
            @"<NewInternalPort>%u</NewInternalPort><NewInternalClient>%@</NewInternalClient>"
            @"<NewEnabled>%d</NewEnabled><NewPortMappingDescription>%@</NewPortMappingDescription>"
            @"<NewLeaseDuration>%ld</NewLeaseDuration>",
            extPort, [proto uppercaseString], intPort, clientIp, enabled ? 1 : 0, AGXmlEscape(desc), (long)remSec];
}

BOOL AGUpnpSendAll(int fd, const void *buf, size_t len) {
    const uint8_t *p = (const uint8_t *)buf;
    size_t remaining = len;
    while (remaining > 0) {
        ssize_t n = send(fd, p, remaining, 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            return NO;
        }
        if (n == 0) return NO;
        p += (size_t)n;
        remaining -= (size_t)n;
    }
    return YES;
}

NSDictionary *AGUpnpReadHttpRequest(int fd, NSUInteger maxHeaderBytes, NSUInteger maxBodyBytes) {
    NSMutableData *raw = [NSMutableData data];
    char chunk[4096];
    NSUInteger expectedTotal = 0;
    NSRange headerEnd = NSMakeRange(NSNotFound, 0);
    NSData *sep = [@"\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding];
    NSUInteger maxTotal = maxHeaderBytes + maxBodyBytes;

    while (raw.length < maxTotal) {
        ssize_t n = recv(fd, chunk, sizeof(chunk), 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (n == 0) break;
        [raw appendBytes:chunk length:(NSUInteger)n];
        if (headerEnd.location == NSNotFound) {
            headerEnd = [raw rangeOfData:sep options:0 range:NSMakeRange(0, raw.length)];
            if (headerEnd.location == NSNotFound && raw.length > maxHeaderBytes) {
                return @{ @"error_status": @"431 Request Header Fields Too Large", @"error_body": @"Headers Too Large" };
            }
            if (headerEnd.location != NSNotFound) {
                NSString *hdrs = [[NSString alloc] initWithBytes:raw.bytes length:headerEnd.location encoding:NSUTF8StringEncoding] ?: @"";
                NSInteger contentLen = 0;
                for (NSString *line in [hdrs componentsSeparatedByString:@"\r\n"]) {
                    if ([[line lowercaseString] hasPrefix:@"content-length:"]) {
                        if (!AGUpnpParseStrictInt([line substringFromIndex:15], &contentLen) || contentLen < 0) {
                            return @{ @"error_status": @"400 Bad Request", @"error_body": @"Invalid Content-Length" };
                        }
                        if ((NSUInteger)contentLen > maxBodyBytes) {
                            return @{ @"error_status": @"413 Payload Too Large", @"error_body": @"Payload Too Large" };
                        }
                    }
                }
                expectedTotal = headerEnd.location + 4 + (NSUInteger)contentLen;
            }
        }
        if (expectedTotal > 0 && raw.length >= expectedTotal) break;
    }

    if (headerEnd.location == NSNotFound) return nil;
    NSString *hdrs = [[NSString alloc] initWithBytes:raw.bytes length:headerEnd.location encoding:NSUTF8StringEncoding] ?: @"";
    NSUInteger bodyOff = headerEnd.location + 4;
    NSUInteger bodyLen = (expectedTotal > bodyOff && raw.length >= expectedTotal)
                         ? (expectedTotal - bodyOff)
                         : (raw.length > bodyOff ? (raw.length - bodyOff) : 0);
    NSString *body = (bodyLen > 0)
                     ? ([[NSString alloc] initWithBytes:(const uint8_t *)raw.bytes + bodyOff length:bodyLen encoding:NSUTF8StringEncoding] ?: @"")
                     : @"";
    NSArray<NSString *> *lines = [hdrs componentsSeparatedByString:@"\r\n"];
    if (lines.count == 0) return nil;
    NSArray<NSString *> *reqParts = [lines[0] componentsSeparatedByString:@" "];
    if (reqParts.count < 2) return nil;
    return @{ @"method": reqParts[0], @"path": reqParts[1], @"headers": lines, @"body": body };
}
