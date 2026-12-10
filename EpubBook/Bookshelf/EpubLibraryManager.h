//
//  EpubLibraryManager.h
//  EpubBook
//
//  书架的数据层：导入、删除、封面提取、路径约定。
//  存储约定沿用旧代码：
//    Documents/books/<bookId>.epub|.pdf       原始文件（PDF 不解压）
//    Documents/EpubSDK/EpubDirectory/<bookId>/ 解压后的书
//    Documents/covers/<bookId>.png            书架封面
//

#import <UIKit/UIKit.h>
#import "EpubDataBase.h"

NS_ASSUME_NONNULL_BEGIN

extern NSString * const EpubLibraryDidChangeNotification;

/// 导入失败的原因
typedef NS_ENUM(NSInteger, EpubImportError) {
    EpubImportErrorUnreadable = 1,   // 读不到文件（权限或文件损坏）
    EpubImportErrorUnsupported,      // 不是支持的格式
    EpubImportErrorEmpty,            // 文件是空的
    EpubImportErrorCorrupt,          // 解压失败，不是有效的 EPUB
};

typedef NS_ENUM(NSInteger, EpubBookFormat) {
    EpubBookFormatEPUB,
    EpubBookFormatPDF,
};

@interface EpubLibraryManager : NSObject

+ (instancetype)shared;

/// 文件选择器和 Wi-Fi 上传都支持这些扩展名（小写）：epub、pdf
+ (NSArray<NSString *> *)supportedExtensions;

/// 按最后阅读/导入时间倒序
- (NSArray<EpubBookModel *> *)allBooks;

- (NSString *)epubPathForBookId:(NSString *)bookId;
- (NSString *)unzippedPathForBookId:(NSString *)bookId;
- (EpubBookFormat)formatOfBook:(EpubBookModel *)book;
/// 原文件路径（.epub 或 .pdf），分享时用
- (NSString *)filePathForBook:(EpubBookModel *)book;

/**
 导入一本书。url 可以是沙盒外（文件 App、其它 App）的地址，内部会处理安全作用域。
 导入后书会出现在 allBooks 里，并发出 EpubLibraryDidChangeNotification。
 */
- (nullable EpubBookModel *)importFileAtURL:(NSURL *)url
                                  error:(NSError *_Nullable *_Nullable)error;

/**
 从内存数据导入，Wi-Fi 上传用。name 用来判断格式和显示标题。
 */
- (nullable EpubBookModel *)importData:(NSData *)data
                              fileName:(NSString *)name
                           error:(NSError *_Nullable *_Nullable)error;

/// 封面；没有封面文件时返回根据书名生成的占位图
- (UIImage *)coverForBook:(EpubBookModel *)book;

- (BOOL)deleteBook:(EpubBookModel *)book error:(NSError *_Nullable *_Nullable)error;

/// 第一次启动时把 App 自带的《小王子》放上书架，之后不再放（用户删了也不会回来）
- (void)seedSampleBookIfNeeded;

/// 打开一本书时调用，更新阅读时间，书架按它排序
- (void)markBookOpened:(EpubBookModel *)book;

/// 确认书可以打开：EPUB 要解压好（解压目录丢失时会从原文件重新解压），PDF 只要原文件在。返回 NO 表示原文件也没了
- (BOOL)hasUnzippedBook:(EpubBookModel *)book;

@end

NS_ASSUME_NONNULL_END
