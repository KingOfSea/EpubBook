//
//  EpubWiFiTransferServer.h
//  EpubBook
//
//  Wi-Fi 传书：在手机上起一个 HTTP 服务，同一局域网里的电脑用浏览器打开地址，
//  拖入文件即可上传到书架。只依赖系统的 Network 框架，不引入第三方库。
//
//  支持的请求：
//    GET  /         上传页面
//    GET  /books    书架里的书（JSON）
//    POST /upload   上传一本书（multipart/form-data，或者请求体就是文件、文件名放在 X-File-Name 头里）
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class EpubWiFiTransferServer;
@class EpubBookModel;

@protocol EpubWiFiTransferServerDelegate <NSObject>
@optional
/// 收到一本书（已经导入书架）。主线程回调。
- (void)transferServer:(EpubWiFiTransferServer *)server didImportBook:(EpubBookModel *)book;
/// 上传的文件导入失败。主线程回调。
- (void)transferServer:(EpubWiFiTransferServer *)server didFailWithFileName:(NSString *)name error:(NSError *)error;
/// 服务状态变化（启动成功、失败、停止）。主线程回调。
- (void)transferServerStateDidChange:(EpubWiFiTransferServer *)server;
@end

@interface EpubWiFiTransferServer : NSObject

@property (nonatomic, weak, nullable) id<EpubWiFiTransferServerDelegate> delegate;

/// 是否正在监听
@property (nonatomic, readonly, getter=isRunning) BOOL running;

/// 例如 http://192.168.1.23:8080；没连 Wi-Fi 或服务没启动时为 nil
@property (nonatomic, readonly, copy, nullable) NSString *address;

/// 启动失败时的原因
@property (nonatomic, readonly, copy, nullable) NSString *lastError;

- (void)start;
- (void)stop;

/// 单个文件上限，默认 300 MB
@property (nonatomic, assign) NSUInteger maxUploadBytes;

@end

NS_ASSUME_NONNULL_END
