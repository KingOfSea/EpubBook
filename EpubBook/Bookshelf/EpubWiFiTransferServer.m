//
//  EpubWiFiTransferServer.m
//  EpubBook
//

#import "EpubWiFiTransferServer.h"
#import "EpubLibraryManager.h"
#import <Network/Network.h>
#import <ifaddrs.h>
#import <arpa/inet.h>
#import <net/if.h>

static const uint16_t kPreferredPort = 8080;
static const NSUInteger kMaxHeaderBytes = 16 * 1024;

#pragma mark - 单个连接

/// 一个 HTTP 连接：读请求头 → 把请求体写到临时文件 → 处理 → 回应 → 关闭。
/// 请求体写文件而不是放内存，几百 MB 的 PDF 也不会把内存撑爆。
@interface EpubHTTPConnection : NSObject
@property (nonatomic, strong) nw_connection_t connection;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) NSMutableData *headerBuffer;
@property (nonatomic, copy) NSString *method;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *headers;
@property (nonatomic, assign) unsigned long long contentLength;
@property (nonatomic, assign) unsigned long long received;
@property (nonatomic, copy) NSString *bodyPath;
@property (nonatomic, strong) NSFileHandle *bodyHandle;
@property (nonatomic, assign) NSUInteger maxUploadBytes;
@property (nonatomic, copy) void (^onRequest)(EpubHTTPConnection *conn);
@property (nonatomic, copy) void (^onClose)(EpubHTTPConnection *conn);
@end

@implementation EpubHTTPConnection

- (void)start {
    self.headerBuffer = [NSMutableData data];
    nw_connection_set_queue(self.connection, self.queue);
    __weak typeof(self) weakSelf = self;
    nw_connection_set_state_changed_handler(self.connection, ^(nw_connection_state_t state, nw_error_t error) {
        if (state == nw_connection_state_failed || state == nw_connection_state_cancelled) {
            [weakSelf cleanup];
        }
    });
    nw_connection_start(self.connection);
    [self receive];
}

- (void)receive {
    __weak typeof(self) weakSelf = self;
    nw_connection_receive(self.connection, 1, 256 * 1024,
                          ^(dispatch_data_t content, nw_content_context_t context, bool isComplete, nw_error_t error) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        if (error) {
            [self close];
            return;
        }
        if (content) {
            [self consume:content];
        }
        if (self.method && self.received >= self.contentLength) {
            [self finishBody];
            return;
        }
        if (isComplete) {
            [self close];
            return;
        }
        [self receive];
    });
}

- (void)consume:(dispatch_data_t)content {
    dispatch_data_apply(content, ^bool(dispatch_data_t region, size_t offset, const void *buffer, size_t size) {
        NSData *chunk = [NSData dataWithBytes:buffer length:size];
        if (self.method == nil) {
            [self.headerBuffer appendData:chunk];
            NSRange end = [self.headerBuffer rangeOfData:[@"\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding]
                                                 options:0
                                                   range:NSMakeRange(0, self.headerBuffer.length)];
            if (end.location == NSNotFound) {
                if (self.headerBuffer.length > kMaxHeaderBytes) {
                    [self respondStatus:431 type:@"text/plain" body:[@"Header too large" dataUsingEncoding:NSUTF8StringEncoding]];
                    return false;
                }
                return true;
            }
            NSData *head = [self.headerBuffer subdataWithRange:NSMakeRange(0, end.location)];
            NSUInteger bodyStart = NSMaxRange(end);
            NSData *rest = [self.headerBuffer subdataWithRange:NSMakeRange(bodyStart, self.headerBuffer.length - bodyStart)];
            if (![self parseHead:head]) {
                [self respondStatus:400 type:@"text/plain" body:[@"Bad request" dataUsingEncoding:NSUTF8StringEncoding]];
                return false;
            }
            if (rest.length) [self appendBody:rest];
        } else {
            [self appendBody:chunk];
        }
        return true;
    });
}

- (BOOL)parseHead:(NSData *)head {
    NSString *text = [[NSString alloc] initWithData:head encoding:NSUTF8StringEncoding]
                     ?: [[NSString alloc] initWithData:head encoding:NSISOLatin1StringEncoding];
    NSArray<NSString *> *lines = [text componentsSeparatedByString:@"\r\n"];
    NSArray<NSString *> *requestLine = [lines.firstObject componentsSeparatedByString:@" "];
    if (requestLine.count < 2) return NO;

    NSMutableDictionary *headers = [NSMutableDictionary dictionary];
    for (NSUInteger i = 1; i < lines.count; i++) {
        NSRange colon = [lines[i] rangeOfString:@":"];
        if (colon.location == NSNotFound) continue;
        NSString *key = [[lines[i] substringToIndex:colon.location] lowercaseString];
        NSString *value = [[lines[i] substringFromIndex:colon.location + 1]
                           stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        headers[key] = value;
    }
    self.headers = headers;
    self.path = [requestLine[1] componentsSeparatedByString:@"?"].firstObject;
    self.contentLength = strtoull([headers[@"content-length"] ?: @"0" UTF8String], NULL, 10);
    self.method = requestLine[0].uppercaseString;

    if (self.contentLength > self.maxUploadBytes) {
        [self respondStatus:413 type:@"application/json"
                       body:[self jsonWithOK:NO message:@"文件太大"]];
        return YES;
    }
    if (self.contentLength > 0) {
        self.bodyPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                         [NSString stringWithFormat:@"upload-%@", [NSUUID UUID].UUIDString]];
        [[NSFileManager defaultManager] createFileAtPath:self.bodyPath contents:nil attributes:nil];
        self.bodyHandle = [NSFileHandle fileHandleForWritingAtPath:self.bodyPath];
    }
    return YES;
}

- (void)appendBody:(NSData *)data {
    if (self.bodyHandle == nil) return;
    unsigned long long remaining = self.contentLength - self.received;
    if (data.length > remaining) {
        data = [data subdataWithRange:NSMakeRange(0, (NSUInteger)remaining)];
    }
    [self.bodyHandle writeData:data];
    self.received += data.length;
}

- (void)finishBody {
    [self.bodyHandle closeFile];
    self.bodyHandle = nil;
    if (self.onRequest) self.onRequest(self);
}

#pragma mark 回应

- (NSData *)jsonWithOK:(BOOL)ok message:(NSString *)message {
    return [NSJSONSerialization dataWithJSONObject:@{@"ok": @(ok), @"message": message ?: @""} options:0 error:nil];
}

- (void)respondStatus:(NSInteger)status type:(NSString *)type body:(NSData *)body {
    NSDictionary *reasons = @{@200: @"OK", @400: @"Bad Request", @404: @"Not Found",
                              @405: @"Method Not Allowed", @413: @"Payload Too Large",
                              @415: @"Unsupported Media Type", @431: @"Request Header Fields Too Large",
                              @500: @"Internal Server Error"};
    NSString *head = [NSString stringWithFormat:
                      @"HTTP/1.1 %ld %@\r\nContent-Type: %@\r\nContent-Length: %lu\r\n"
                      @"Cache-Control: no-store\r\nConnection: close\r\n\r\n",
                      (long)status, reasons[@(status)] ?: @"OK", type, (unsigned long)body.length];
    NSMutableData *out = [[head dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [out appendData:body];

    dispatch_data_t data = dispatch_data_create(out.bytes, out.length, self.queue, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    __weak typeof(self) weakSelf = self;
    nw_connection_send(self.connection, data, NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, true, ^(nw_error_t error) {
        [weakSelf close];
    });
}

- (void)close {
    nw_connection_cancel(self.connection);
}

- (void)cleanup {
    [self.bodyHandle closeFile];
    self.bodyHandle = nil;
    if (self.bodyPath) {
        [[NSFileManager defaultManager] removeItemAtPath:self.bodyPath error:nil];
        self.bodyPath = nil;
    }
    if (self.onClose) {
        void (^onClose)(EpubHTTPConnection *) = self.onClose;
        self.onClose = nil;
        onClose(self);
    }
}

@end

#pragma mark - 服务

@interface EpubWiFiTransferServer ()
@property (nonatomic, strong) nw_listener_t listener;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) NSMutableSet<EpubHTTPConnection *> *connections;
@property (nonatomic, assign, readwrite) BOOL running;
@property (nonatomic, copy, readwrite) NSString *address;
@property (nonatomic, copy, readwrite) NSString *lastError;
@property (nonatomic, assign) BOOL triedFallbackPort;
@end

@implementation EpubWiFiTransferServer

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.epubbook.wifi-transfer", DISPATCH_QUEUE_SERIAL);
        _connections = [NSMutableSet set];
        _maxUploadBytes = 300 * 1024 * 1024;
    }
    return self;
}

- (void)dealloc {
    // 对象正在释放，只关掉监听和连接，不再回调代理
    [self teardown];
}

- (void)start {
    if (self.listener) return;
    self.triedFallbackPort = NO;
    self.lastError = nil;
    [self startListeningOnPort:kPreferredPort];
}

- (void)startListeningOnPort:(uint16_t)port {
    nw_parameters_t params = nw_parameters_create_secure_tcp(NW_PARAMETERS_DISABLE_PROTOCOL,
                                                             NW_PARAMETERS_DEFAULT_CONFIGURATION);
    nw_parameters_set_reuse_local_address(params, true);
    NSString *portString = [NSString stringWithFormat:@"%u", port];
    nw_listener_t listener = nw_listener_create_with_port(portString.UTF8String, params);
    if (listener == nil) {
        [self failWithMessage:@"无法创建监听"];
        return;
    }
    self.listener = listener;
    nw_listener_set_queue(listener, self.queue);

    __weak typeof(self) weakSelf = self;
    nw_listener_set_state_changed_handler(listener, ^(nw_listener_state_t state, nw_error_t error) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || self.listener != listener) return;
        switch (state) {
            case nw_listener_state_ready: {
                uint16_t actual = nw_listener_get_port(listener);
                NSString *ip = [self.class localIPAddress];
                dispatch_async(dispatch_get_main_queue(), ^{
                    self.running = YES;
                    self.address = ip ? [NSString stringWithFormat:@"http://%@:%u", ip, actual] : nil;
                    self.lastError = ip ? nil : @"没有连接 Wi-Fi";
                    [self notifyState];
                });
                break;
            }
            case nw_listener_state_failed: {
                nw_listener_cancel(listener);
                self.listener = nil;
                // 8080 被占用时换一个系统分配的端口
                if (!self.triedFallbackPort) {
                    self.triedFallbackPort = YES;
                    [self startListeningOnPort:0];
                } else {
                    [self failWithMessage:@"端口不可用，传书服务没有启动"];
                }
                break;
            }
            default:
                break;
        }
    });
    nw_listener_set_new_connection_handler(listener, ^(nw_connection_t connection) {
        [weakSelf acceptConnection:connection];
    });
    nw_listener_start(listener);
}

- (void)failWithMessage:(NSString *)message {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.running = NO;
        self.address = nil;
        self.lastError = message;
        [self notifyState];
    });
}

- (void)teardown {
    nw_listener_t listener = _listener;
    _listener = nil;
    if (listener) nw_listener_cancel(listener);
    // 块里只持有连接集合，不持有 self：dealloc 里调用时 self 已经在释放，
    // 等块在队列上执行时再访问 self 就是野指针
    NSMutableSet<EpubHTTPConnection *> *connections = _connections;
    dispatch_async(_queue, ^{
        for (EpubHTTPConnection *conn in connections.allObjects) {
            [conn close];
        }
    });
}

- (void)stop {
    [self teardown];
    if (self.running) {
        self.running = NO;
        self.address = nil;
        [self notifyState];
    }
}

- (void)notifyState {
    if ([self.delegate respondsToSelector:@selector(transferServerStateDidChange:)]) {
        [self.delegate transferServerStateDidChange:self];
    }
}

#pragma mark 连接与路由

- (void)acceptConnection:(nw_connection_t)connection {
    EpubHTTPConnection *conn = [EpubHTTPConnection new];
    conn.connection = connection;
    conn.queue = self.queue;
    conn.maxUploadBytes = self.maxUploadBytes;
    __weak typeof(self) weakSelf = self;
    conn.onRequest = ^(EpubHTTPConnection *c) {
        [weakSelf handleRequest:c];
    };
    conn.onClose = ^(EpubHTTPConnection *c) {
        [weakSelf.connections removeObject:c];
    };
    [self.connections addObject:conn];
    [conn start];
}

- (void)handleRequest:(EpubHTTPConnection *)conn {
    NSString *method = conn.method;
    NSString *path = conn.path;

    if ([method isEqualToString:@"GET"] && ([path isEqualToString:@"/"] || [path isEqualToString:@"/index.html"])) {
        [conn respondStatus:200 type:@"text/html; charset=utf-8"
                       body:[[self.class uploadPageHTML] dataUsingEncoding:NSUTF8StringEncoding]];
        return;
    }
    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/books"]) {
        __block NSData *json;
        dispatch_sync(dispatch_get_main_queue(), ^{
            NSMutableArray *list = [NSMutableArray array];
            for (EpubBookModel *book in [[EpubLibraryManager shared] allBooks]) {
                [list addObject:@{@"name": book.bookName ?: @""}];
            }
            json = [NSJSONSerialization dataWithJSONObject:list options:0 error:nil];
        });
        [conn respondStatus:200 type:@"application/json; charset=utf-8" body:json];
        return;
    }
    if ([path isEqualToString:@"/upload"]) {
        if (![method isEqualToString:@"POST"]) {
            [conn respondStatus:405 type:@"text/plain" body:[@"Use POST" dataUsingEncoding:NSUTF8StringEncoding]];
            return;
        }
        [self handleUpload:conn];
        return;
    }
    [conn respondStatus:404 type:@"text/plain" body:[@"Not found" dataUsingEncoding:NSUTF8StringEncoding]];
}

- (void)handleUpload:(EpubHTTPConnection *)conn {
    if (conn.bodyPath == nil || conn.received == 0) {
        [conn respondStatus:400 type:@"application/json; charset=utf-8" body:[conn jsonWithOK:NO message:@"没有收到文件"]];
        return;
    }
    NSData *body = [NSData dataWithContentsOfFile:conn.bodyPath options:NSDataReadingMappedIfSafe error:nil];
    NSString *contentType = conn.headers[@"content-type"] ?: @"";
    NSString *fileName = nil;
    NSData *fileData = nil;

    if ([contentType.lowercaseString hasPrefix:@"multipart/form-data"]) {
        [self.class extractFileFromMultipart:body contentType:contentType name:&fileName data:&fileData];
    } else {
        // 网页上传走这里：请求体就是文件，文件名放在 X-File-Name 里（URL 编码）
        fileName = [conn.headers[@"x-file-name"] stringByRemovingPercentEncoding];
        fileData = body;
    }
    if (fileData.length == 0) {
        [conn respondStatus:400 type:@"application/json; charset=utf-8" body:[conn jsonWithOK:NO message:@"没有找到文件内容"]];
        return;
    }
    fileName = fileName.lastPathComponent.length ? fileName.lastPathComponent : @"未命名";

    // 导入要写数据库，回到主线程做，和书架界面用同一条线程
    __block EpubBookModel *book = nil;
    __block NSError *error = nil;
    dispatch_sync(dispatch_get_main_queue(), ^{
        book = [[EpubLibraryManager shared] importData:fileData fileName:fileName error:&error];
        if (book) {
            if ([self.delegate respondsToSelector:@selector(transferServer:didImportBook:)]) {
                [self.delegate transferServer:self didImportBook:book];
            }
        } else if ([self.delegate respondsToSelector:@selector(transferServer:didFailWithFileName:error:)]) {
            [self.delegate transferServer:self didFailWithFileName:fileName error:error];
        }
    });

    if (book) {
        [conn respondStatus:200 type:@"application/json; charset=utf-8"
                       body:[conn jsonWithOK:YES message:[NSString stringWithFormat:@"《%@》已加入书架", book.bookName]]];
    } else {
        [conn respondStatus:415 type:@"application/json; charset=utf-8"
                       body:[conn jsonWithOK:NO message:error.localizedDescription ?: @"导入失败"]];
    }
}

/// 取 multipart 里第一个带 filename 的部分
+ (void)extractFileFromMultipart:(NSData *)body
                     contentType:(NSString *)contentType
                            name:(NSString **)outName
                            data:(NSData **)outData {
    NSString *boundary = nil;
    for (NSString *part in [contentType componentsSeparatedByString:@";"]) {
        NSString *trimmed = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([trimmed.lowercaseString hasPrefix:@"boundary="]) {
            boundary = [[trimmed substringFromIndex:9] stringByTrimmingCharactersInSet:
                        [NSCharacterSet characterSetWithCharactersInString:@"\""]];
        }
    }
    if (boundary.length == 0) return;

    NSData *delimiter = [[@"--" stringByAppendingString:boundary] dataUsingEncoding:NSUTF8StringEncoding];
    NSData *crlf2 = [@"\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding];
    NSRange search = NSMakeRange(0, body.length);
    NSRange start = [body rangeOfData:delimiter options:0 range:search];
    while (start.location != NSNotFound) {
        NSUInteger partStart = NSMaxRange(start);
        NSRange next = [body rangeOfData:delimiter options:0 range:NSMakeRange(partStart, body.length - partStart)];
        if (next.location == NSNotFound) break;

        NSRange headEnd = [body rangeOfData:crlf2 options:0 range:NSMakeRange(partStart, next.location - partStart)];
        if (headEnd.location != NSNotFound) {
            NSString *head = [[NSString alloc] initWithData:[body subdataWithRange:NSMakeRange(partStart, headEnd.location - partStart)]
                                                   encoding:NSUTF8StringEncoding];
            NSRange fn = [head rangeOfString:@"filename=\""];
            if (fn.location != NSNotFound) {
                NSUInteger nameStart = NSMaxRange(fn);
                NSRange quote = [head rangeOfString:@"\"" options:0 range:NSMakeRange(nameStart, head.length - nameStart)];
                if (quote.location != NSNotFound) {
                    *outName = [head substringWithRange:NSMakeRange(nameStart, quote.location - nameStart)];
                }
                NSUInteger dataStart = NSMaxRange(headEnd);
                NSUInteger dataEnd = next.location >= 2 ? next.location - 2 : next.location;  // 去掉 \r\n
                if (dataEnd > dataStart) {
                    *outData = [body subdataWithRange:NSMakeRange(dataStart, dataEnd - dataStart)];
                }
                return;
            }
        }
        start = next;
    }
}

#pragma mark 工具

/// 优先取 Wi-Fi（en0）的 IPv4 地址
+ (NSString *)localIPAddress {
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces) != 0) return nil;
    NSString *wifi = nil, *fallback = nil;
    for (struct ifaddrs *it = interfaces; it; it = it->ifa_next) {
        if (!it->ifa_addr || it->ifa_addr->sa_family != AF_INET) continue;
        if (!(it->ifa_flags & IFF_UP) || (it->ifa_flags & IFF_LOOPBACK)) continue;
        char buf[INET_ADDRSTRLEN];
        inet_ntop(AF_INET, &((struct sockaddr_in *)it->ifa_addr)->sin_addr, buf, sizeof buf);
        NSString *name = @(it->ifa_name);
        NSString *ip = @(buf);
        if ([name isEqualToString:@"en0"]) {
            wifi = ip;
        } else if (!fallback && [name hasPrefix:@"en"]) {
            fallback = ip;
        }
    }
    freeifaddrs(interfaces);
    return wifi ?: fallback;
}

+ (NSString *)uploadPageHTML {
    static NSString *html;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        html = @"<!doctype html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\">"
        "<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">"
        "<title>EpubBook 传书</title><style>"
        ":root{--bg:#f6f3ec;--card:#fff;--ink:#1d2433;--sub:#6b7280;--line:#e4ded1;--accent:#e07a18;--ok:#2e7d4f;--err:#c0392b}"
        "@media (prefers-color-scheme:dark){:root{--bg:#141a26;--card:#1d2535;--ink:#e8e6e1;--sub:#9aa3b2;--line:#2c364a;--accent:#f39a3d;--ok:#5cc28a;--err:#ef6f61}}"
        "*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font:15px/1.6 -apple-system,BlinkMacSystemFont,'PingFang SC',sans-serif}"
        "main{max-width:640px;margin:0 auto;padding:40px 16px}"
        "h1{font-size:24px;margin:0 0 4px}p.sub{color:var(--sub);margin:0 0 24px}"
        "#drop{display:block;border:2px dashed var(--line);border-radius:16px;background:var(--card);padding:48px 16px;text-align:center;cursor:pointer;transition:.15s}"
        "#drop.over{border-color:var(--accent);background:color-mix(in srgb,var(--accent) 8%,var(--card))}"
        "#drop strong{display:block;font-size:17px;margin-bottom:4px}#drop span{color:var(--sub);font-size:13px}"
        "ul{list-style:none;padding:0;margin:20px 0 0}li{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:12px 14px;margin-bottom:8px}"
        ".row{display:flex;justify-content:space-between;gap:12px}.name{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}"
        ".st{color:var(--sub);font-size:13px;flex:none}.st.ok{color:var(--ok)}.st.err{color:var(--err)}"
        ".bar{height:4px;background:var(--line);border-radius:2px;margin-top:8px;overflow:hidden}.bar i{display:block;height:100%;width:0;background:var(--accent);transition:width .1s}"
        "</style></head><body><main>"
        "<h1>传书到 EpubBook</h1><p class=\"sub\">手机和电脑连在同一个 Wi-Fi 下，把书拖进下面的框里。传书期间请让手机停在传书页面。</p>"
        "<label id=\"drop\"><strong>拖入文件，或点这里选择</strong><span>支持 EPUB 和 PDF，可以一次选多本</span>"
        "<input id=\"file\" type=\"file\" multiple accept=\".epub,.pdf,application/epub+zip,application/pdf\" hidden></label>"
        "<ul id=\"list\"></ul></main><script>"
        "const drop=document.getElementById('drop'),input=document.getElementById('file'),list=document.getElementById('list');"
        "let queue=Promise.resolve();"
        "function add(files){for(const f of files){const li=document.createElement('li');"
        "li.innerHTML='<div class=\"row\"><span class=\"name\"></span><span class=\"st\">等待中</span></div><div class=\"bar\"><i></i></div>';"
        "li.querySelector('.name').textContent=f.name;list.prepend(li);queue=queue.then(()=>send(f,li));}}"
        "function send(f,li){return new Promise(done=>{const st=li.querySelector('.st'),bar=li.querySelector('.bar i');"
        "const x=new XMLHttpRequest();x.open('POST','/upload');x.setRequestHeader('X-File-Name',encodeURIComponent(f.name));"
        "x.upload.onprogress=e=>{if(e.lengthComputable){const p=Math.round(e.loaded/e.total*100);bar.style.width=p+'%';st.textContent=p+'%';}};"
        "x.onload=()=>{let r={};try{r=JSON.parse(x.responseText)}catch(e){}"
        "st.textContent=r.message||(x.status==200?'完成':'失败');st.className='st '+(r.ok?'ok':'err');bar.style.width='100%';done();};"
        "x.onerror=()=>{st.textContent='连接断开，请确认手机停在传书页面';st.className='st err';done();};x.send(f);});}"
        "input.onchange=()=>{add(input.files);input.value='';};"
        "['dragenter','dragover'].forEach(t=>drop.addEventListener(t,e=>{e.preventDefault();drop.classList.add('over');}));"
        "['dragleave','drop'].forEach(t=>drop.addEventListener(t,e=>{e.preventDefault();drop.classList.remove('over');}));"
        "drop.addEventListener('drop',e=>add(e.dataTransfer.files));"
        "</script></body></html>";
    });
    return html;
}

@end
