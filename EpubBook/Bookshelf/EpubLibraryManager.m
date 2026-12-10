//
//  EpubLibraryManager.m
//  EpubBook
//

#import "EpubLibraryManager.h"
#import <CommonCrypto/CommonCrypto.h>
#import "FileManagerUtil.h"
#import "SSZipArchive.h"
#import <PDFKit/PDFKit.h>

NSString * const EpubLibraryDidChangeNotification = @"EpubLibraryDidChangeNotification";

static NSString * const kBooksDir = @"Documents/books";
static NSString * const kUnzippedDir = @"Documents/EpubSDK/EpubDirectory";
static NSString * const kCoversDir = @"Documents/covers";

#pragma mark - XML 小工具

@interface EpubOPFPathParser : NSObject <NSXMLParserDelegate>
@property (nonatomic, copy) NSString *fullPath;
@end

@interface EpubOPFCoverParser : NSObject <NSXMLParserDelegate>
@property (nonatomic, copy) NSString *coverItemId;
@property (nonatomic, copy) NSString *coverHref;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, strong) NSMutableString *titleBuffer;
@end

@interface EpubLibraryManager ()
@property (nonatomic, strong) NSCache<NSString *, UIImage *> *coverCache;
@end

@implementation EpubLibraryManager

+ (instancetype)shared {
    static EpubLibraryManager *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [EpubLibraryManager new];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _coverCache = [NSCache new];
        _coverCache.countLimit = 40;
    }
    return self;
}

+ (NSArray<NSString *> *)supportedExtensions {
    // EPUB 走旧阅读器，PDF 先用系统 PDFKit 读；TXT 等新引擎（reader-core）接入后再放开
    return @[@"epub", @"pdf"];
}

#pragma mark - 路径

/// 书的 ID：文件内容 SHA-256 的前 16 字节。同一个文件重复导入得到同一个 ID，用来去重
- (NSString *)bookIdForData:(NSData *)data {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:32];
    for (int i = 0; i < 16; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

- (NSString *)documentsPath {
    return [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
}

- (NSString *)epubPathForBookId:(NSString *)bookId {
    NSString *path = [NSString stringWithFormat:@"%@/%@.epub", kBooksDir, bookId];
    return [NSHomeDirectory() stringByAppendingPathComponent:path];
}

- (NSString *)pdfPathForBookId:(NSString *)bookId {
    NSString *path = [NSString stringWithFormat:@"%@/%@.pdf", kBooksDir, bookId];
    return [NSHomeDirectory() stringByAppendingPathComponent:path];
}

- (EpubBookFormat)formatOfBook:(EpubBookModel *)book {
    // 数据库没有格式字段，按原文件的扩展名判断
    if ([[NSFileManager defaultManager] fileExistsAtPath:[self pdfPathForBookId:book.bookId]]) {
        return EpubBookFormatPDF;
    }
    return EpubBookFormatEPUB;
}

- (NSString *)filePathForBook:(EpubBookModel *)book {
    return [self formatOfBook:book] == EpubBookFormatPDF ? [self pdfPathForBookId:book.bookId]
                                                         : [self epubPathForBookId:book.bookId];
}

- (NSString *)unzippedPathForBookId:(NSString *)bookId {
    NSString *path = [NSString stringWithFormat:@"%@/%@/", kUnzippedDir, bookId];
    return [NSHomeDirectory() stringByAppendingPathComponent:path];
}

- (NSString *)coverPathForBookId:(NSString *)bookId {
    NSString *path = [NSString stringWithFormat:@"%@/%@.png", kCoversDir, bookId];
    return [NSHomeDirectory() stringByAppendingPathComponent:path];
}

#pragma mark - 查询

- (NSArray<EpubBookModel *> *)allBooks {
    NSArray<EpubBookModel *> *books = [EpubDataBase getAllbooks];
    return [books sortedArrayUsingComparator:^NSComparisonResult(EpubBookModel *a, EpubBookModel *b) {
        // lastTime 是字符串，按 ISO 或时间戳都能直接比
        return [EpubValidString(b.lastTime) compare:EpubValidString(a.lastTime)];
    }];
}

#pragma mark - 导入

- (nullable EpubBookModel *)importFileAtURL:(NSURL *)url
                                  error:(NSError *_Nullable *_Nullable)error {
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSData *data = [NSData dataWithContentsOfURL:url options:0 error:error];
    if (scoped) {
        [url stopAccessingSecurityScopedResource];
    }
    if (data == nil) {
        if (error && *error == nil) {
            *error = [self errorWithCode:EpubImportErrorUnreadable];
        }
        return nil;
    }
    return [self importData:data fileName:url.lastPathComponent error:error];
}

- (nullable EpubBookModel *)importData:(NSData *)data
                              fileName:(NSString *)name
                           error:(NSError *_Nullable *_Nullable)error {
    if (data.length == 0) {
        if (error) *error = [self errorWithCode:EpubImportErrorEmpty];
        return nil;
    }

    NSString *ext = name.pathExtension.lowercaseString;
    if (ext.length == 0) {
        // Wi-Fi 上传偶尔拿不到正确的文件名，按内容判断：ZIP 开头就是 EPUB
        uint8_t head[4] = {0};
        [data getBytes:head length:MIN(data.length, 4)];
        if (head[0] == 'P' && head[1] == 'K') {
            ext = @"epub";
        } else if (memcmp(head, "%PDF", 4) == 0) {
            ext = @"pdf";
        }
    }
    if (![[self.class supportedExtensions] containsObject:ext]) {
        if (error) *error = [self errorWithCode:EpubImportErrorUnsupported];
        return nil;
    }

    BOOL isPDF = [ext isEqualToString:@"pdf"];
    NSString *bookId = [self bookIdForData:data];
    NSString *filePath = isPDF ? [self pdfPathForBookId:bookId] : [self epubPathForBookId:bookId];

    if ([[NSFileManager defaultManager] fileExistsAtPath:filePath]) {
        // 同一本书再导入一次：直接返回已有记录，不重复入库
        EpubBookModel *existing = [EpubDataBase bookModelWithBookId:bookId];
        if (existing) {
            return existing;
        }
    }

    [FileManagerUtil cycleCreateWithPath:filePath];
    if (![data writeToFile:filePath atomically:YES]) {
        if (error) *error = [self errorWithCode:EpubImportErrorUnreadable];
        return nil;
    }

    EpubBookModel *book = [EpubBookModel new];
    book.bookId = bookId;
    book.bookName = name.stringByDeletingPathExtension.length ? name.stringByDeletingPathExtension : bookId;
    book.isBuy = YES;
    book.isDownloaded = YES;
    book.lastTime = [NSString stringWithFormat:@"%f", [[NSDate date] timeIntervalSince1970]];
    book.currentChapter = 0;
    book.currentIndex = 0;

    NSString *title = nil;
    BOOL valid = isPDF ? [self preparePDFAtPath:filePath bookId:bookId title:&title error:error]
                       : [self prepareEpubAtPath:filePath bookId:bookId title:&title];
    if (!valid) {
        [[NSFileManager defaultManager] removeItemAtPath:filePath error:nil];
        if (error && *error == nil) *error = [self errorWithCode:EpubImportErrorCorrupt];
        return nil;
    }
    if (title.length) book.bookName = title;

    [EpubDataBase insertBookWithBookModel:book];
    [[NSNotificationCenter defaultCenter] postNotificationName:EpubLibraryDidChangeNotification object:book];
    return book;
}

/// 解压并提取封面。失败说明不是有效的 EPUB。
- (BOOL)prepareEpubAtPath:(NSString *)epubPath bookId:(NSString *)bookId title:(NSString **)outTitle {
    NSString *unzipPath = [self unzippedPathForBookId:bookId];
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:unzipPath]) {
        [fm removeItemAtPath:unzipPath error:nil];
    }
    [FileManagerUtil cycleCreateWithDirectoryPath:unzipPath];

    if (![SSZipArchive unzipFileAtPath:epubPath toDestination:unzipPath]) {
        [fm removeItemAtPath:unzipPath error:nil];
        return NO;
    }

    // 必须有 container.xml，否则不是 EPUB
    NSString *container = [unzipPath stringByAppendingPathComponent:@"META-INF/container.xml"];
    if (![fm fileExistsAtPath:container]) {
        [fm removeItemAtPath:unzipPath error:nil];
        return NO;
    }

    NSString *title = [self extractMetadataFromUnzippedBook:unzipPath bookId:bookId];
    if (outTitle) *outTitle = title;
    return YES;
}

/// 检查 PDF 能否打开，用第一页做封面。加了密码的 PDF 也收下，打开时再问密码
- (BOOL)preparePDFAtPath:(NSString *)path bookId:(NSString *)bookId
                   title:(NSString **)outTitle error:(NSError **)error {
    PDFDocument *doc = [[PDFDocument alloc] initWithURL:[NSURL fileURLWithPath:path]];
    if (doc == nil) {
        if (error) *error = [self errorWithCode:EpubImportErrorCorrupt message:@"这个 PDF 打不开，可能已经损坏"];
        return NO;
    }
    if (doc.isLocked) {
        // 没有密码拿不到页面和书名，书架上用占位封面
        return YES;
    }
    if (doc.pageCount == 0) {
        if (error) *error = [self errorWithCode:EpubImportErrorCorrupt message:@"这个 PDF 里没有页面"];
        return NO;
    }
    PDFPage *first = [doc pageAtIndex:0];
    CGRect bounds = [first boundsForBox:kPDFDisplayBoxCropBox];
    if (bounds.size.width > 0 && bounds.size.height > 0) {
        CGFloat w = 360;
        CGSize size = CGSizeMake(w, round(w * bounds.size.height / bounds.size.width));
        UIImage *thumb = [first thumbnailOfSize:size forBox:kPDFDisplayBoxCropBox];
        if (thumb) {
            [FileManagerUtil cycleCreateWithPath:[self coverPathForBookId:bookId]];
            [UIImagePNGRepresentation(thumb) writeToFile:[self coverPathForBookId:bookId] atomically:YES];
        }
    }
    if (outTitle) *outTitle = [self usableTitleFromPDF:doc];
    return YES;
}

/// PDF 自带的标题经常是 "Microsoft Word - 报告.docx"、"untitled" 这类，不像书名的就不用，退回文件名
- (NSString *)usableTitleFromPDF:(PDFDocument *)doc {
    NSString *title = [doc.documentAttributes[PDFDocumentTitleAttribute] description];
    title = [title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (title.length == 0) return nil;
    NSString *lower = title.lowercaseString;
    NSArray *junkExts = @[@"doc", @"docx", @"ppt", @"pptx", @"xls", @"xlsx", @"pdf", @"tex", @"dvi", @"indd"];
    if ([junkExts containsObject:lower.pathExtension]) return nil;
    if ([lower hasPrefix:@"microsoft "] || [lower hasPrefix:@"untitled"] || [lower isEqualToString:@"title"]) return nil;
    return title;
}

#pragma mark - 封面

/// 读 OPF：保存封面图，返回书名（没有就返回 nil）
- (NSString *)extractMetadataFromUnzippedBook:(NSString *)root bookId:(NSString *)bookId {
    NSString *opfRelative = [self opfPathInContainerForRoot:root];
    if (opfRelative.length == 0) return nil;

    NSString *opfPath = [root stringByAppendingPathComponent:opfRelative];
    EpubOPFCoverParser *opf = [self parseOPFAtPath:opfPath];
    NSString *coverHref = opf.coverHref;
    if (coverHref.length == 0) return opf.title;

    NSString *opfDir = [opfRelative stringByDeletingLastPathComponent];
    NSString *imagePath = [[root stringByAppendingPathComponent:opfDir]
                           stringByAppendingPathComponent:coverHref.stringByRemovingPercentEncoding ?: coverHref];
    UIImage *image = [UIImage imageWithContentsOfFile:imagePath];
    if (image) {
        // 书架上封面最大 300pt 宽，存一份缩小的，省空间也省解码时间
        UIImage *thumb = [self thumbnailOfImage:image maxWidth:360];
        [FileManagerUtil cycleCreateWithPath:[self coverPathForBookId:bookId]];
        [UIImagePNGRepresentation(thumb) writeToFile:[self coverPathForBookId:bookId] atomically:YES];
    }
    return opf.title;
}

- (UIImage *)thumbnailOfImage:(UIImage *)image maxWidth:(CGFloat)maxWidth {
    if (image.size.width <= maxWidth) return image;
    CGFloat scale = maxWidth / image.size.width;
    CGSize size = CGSizeMake(maxWidth, round(image.size.height * scale));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1;
    return [[[UIGraphicsImageRenderer alloc] initWithSize:size format:format] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [image drawInRect:CGRectMake(0, 0, size.width, size.height)];
    }];
}

/// container.xml 里 rootfile 的 full-path，例如 OEBPS/content.opf
- (NSString *)opfPathInContainerForRoot:(NSString *)root {
    NSString *container = [root stringByAppendingPathComponent:@"META-INF/container.xml"];
    NSData *data = [NSData dataWithContentsOfFile:container];
    if (data.length == 0) return nil;

    EpubOPFPathParser *parser = [EpubOPFPathParser new];
    NSXMLParser *xml = [[NSXMLParser alloc] initWithData:data];
    xml.shouldProcessNamespaces = NO;
    xml.delegate = parser;
    [xml parse];
    return parser.fullPath;
}

- (EpubOPFCoverParser *)parseOPFAtPath:(NSString *)opfPath {
    EpubOPFCoverParser *p = [EpubOPFCoverParser new];
    NSData *data = [NSData dataWithContentsOfFile:opfPath];
    if (data.length == 0) return p;
    NSXMLParser *parser = [[NSXMLParser alloc] initWithData:data];
    parser.shouldProcessNamespaces = NO;
    parser.delegate = p;
    [parser parse];
    return p;
}

- (UIImage *)coverForBook:(EpubBookModel *)book {
    UIImage *cached = [self.coverCache objectForKey:book.bookId];
    if (cached) return cached;

    UIImage *cover = [UIImage imageWithContentsOfFile:[self coverPathForBookId:book.bookId]];
    if (cover == nil) {
        cover = [self placeholderCoverWithTitle:book.bookName bookId:book.bookId];
    }
    if (cover) [self.coverCache setObject:cover forKey:book.bookId];
    return cover;
}

/// 没有封面时按书名生成一张，颜色由 bookId 决定，同一本书每次颜色一样
- (UIImage *)placeholderCoverWithTitle:(NSString *)title bookId:(NSString *)bookId {
    CGSize size = CGSizeMake(300, 420);
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size];
    NSArray<NSArray<NSNumber *> *> *palettes = @[
        @[@(0x2E4A6B), @(0x1B2F47)], @[@(0x6B4E2E), @(0x47301B)], @[@(0x4A2E6B), @(0x2F1B47)],
        @[@(0x2E6B57), @(0x1B4736)], @[@(0x6B2E3E), @(0x471B28)], @[@(0x3F5A7A), @(0x26374C)],
    ];
    NSUInteger index = [bookId hash] % palettes.count;
    NSArray<NSNumber *> *palette = palettes[index];

    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextRef ctx = context.CGContext;
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGFloat comps[8] = {
            ((palette[0].unsignedIntValue >> 16) & 0xFF) / 255.0, ((palette[0].unsignedIntValue >> 8) & 0xFF) / 255.0,
            (palette[0].unsignedIntValue & 0xFF) / 255.0, 1,
            ((palette[1].unsignedIntValue >> 16) & 0xFF) / 255.0, ((palette[1].unsignedIntValue >> 8) & 0xFF) / 255.0,
            (palette[1].unsignedIntValue & 0xFF) / 255.0, 1,
        };
        CGGradientRef gradient = CGGradientCreateWithColorComponents(space, comps, NULL, 2);
        CGContextDrawLinearGradient(ctx, gradient, CGPointZero, CGPointMake(0, size.height), 0);
        CGGradientRelease(gradient);
        CGColorSpaceRelease(space);

        // 书名，最多三行
        NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
        ps.alignment = NSTextAlignmentCenter;
        ps.lineBreakMode = NSLineBreakByTruncatingTail;
        NSDictionary *attrs = @{
            NSFontAttributeName: [UIFont systemFontOfSize:26 weight:UIFontWeightSemibold],
            NSForegroundColorAttributeName: [UIColor colorWithWhite:1 alpha:0.92],
            NSParagraphStyleAttributeName: ps,
        };
        // 书名放在封面上部三分之一处，左右各留 28，按实际行数垂直居中，最多三行
        CGFloat maxWidth = size.width - 56;
        CGFloat lineHeight = [attrs[NSFontAttributeName] lineHeight];
        CGRect bounding = [title boundingRectWithSize:CGSizeMake(maxWidth, lineHeight * 3)
                                              options:NSStringDrawingUsesLineFragmentOrigin
                                           attributes:attrs context:nil];
        CGFloat textHeight = MIN(ceil(bounding.size.height), lineHeight * 3);
        CGRect textRect = CGRectMake(28, size.height * 0.36 - textHeight / 2, maxWidth, textHeight);
        [title drawWithRect:textRect
                    options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine
                 attributes:attrs context:nil];
        // 底部一条细线做装饰，让占位封面不那么空
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:1 alpha:0.35].CGColor);
        CGContextFillRect(ctx, CGRectMake(28, size.height - 64, 40, 2));
    }];
}

#pragma mark - 示例书与阅读时间

- (void)seedSampleBookIfNeeded {
    NSString *key = @"EpubLibrarySeededSampleBook";
    if ([[NSUserDefaults standardUserDefaults] boolForKey:key]) return;
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:key];

    NSURL *url = [[NSBundle mainBundle] URLForResource:@"小王子" withExtension:@"epub"];
    if (url) [self importFileAtURL:url error:nil];
}

- (void)markBookOpened:(EpubBookModel *)book {
    book.lastTime = [NSString stringWithFormat:@"%f", [[NSDate date] timeIntervalSince1970]];
    [EpubDataBase updateBookWithBookModel:book];
    [[NSNotificationCenter defaultCenter] postNotificationName:EpubLibraryDidChangeNotification object:book];
}

- (BOOL)hasUnzippedBook:(EpubBookModel *)book {
    NSString *pdfPath = [self pdfPathForBookId:book.bookId];
    if ([[NSFileManager defaultManager] fileExistsAtPath:pdfPath]) {
        // PDF 不用解压，原文件在就行
        return YES;
    }
    NSString *container = [[self unzippedPathForBookId:book.bookId] stringByAppendingPathComponent:@"META-INF/container.xml"];
    if ([[NSFileManager defaultManager] fileExistsAtPath:container]) return YES;
    // 解压目录被清掉了（比如系统清理），从原文件再解一次
    NSString *epubPath = [self epubPathForBookId:book.bookId];
    if (![[NSFileManager defaultManager] fileExistsAtPath:epubPath]) return NO;
    return [self prepareEpubAtPath:epubPath bookId:book.bookId title:NULL];
}

#pragma mark - 删除

- (BOOL)deleteBook:(EpubBookModel *)book error:(NSError *_Nullable *_Nullable)error {
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:[self epubPathForBookId:book.bookId] error:nil];
    [fm removeItemAtPath:[self pdfPathForBookId:book.bookId] error:nil];
    [fm removeItemAtPath:[self unzippedPathForBookId:book.bookId] error:nil];
    [fm removeItemAtPath:[self coverPathForBookId:book.bookId] error:nil];
    [self.coverCache removeObjectForKey:book.bookId];

    BOOL ok = [EpubDataBase deleteBookWithBookModel:book];
    if (!ok && error) {
        *error = [NSError errorWithDomain:@"EpubLibrary" code:1 userInfo:@{NSLocalizedDescriptionKey: @"从数据库删除失败"}];
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:EpubLibraryDidChangeNotification object:book];
    return ok;
}

#pragma mark - 错误

- (NSError *)errorWithCode:(EpubImportError)code message:(NSString *)message {
    return [NSError errorWithDomain:@"EpubLibrary" code:code userInfo:@{NSLocalizedDescriptionKey: message}];
}

- (NSError *)errorWithCode:(EpubImportError)code {
    NSString *message;
    switch (code) {
        case EpubImportErrorUnreadable: message = @"读不到这个文件，换一个再试"; break;
        case EpubImportErrorUnsupported: message = @"暂不支持这种格式，目前能导入 EPUB 和 PDF"; break;
        case EpubImportErrorEmpty: message = @"文件是空的"; break;
        case EpubImportErrorCorrupt: message = @"这个 EPUB 打不开，可能已经损坏"; break;
    }
    return [NSError errorWithDomain:@"EpubLibrary" code:code userInfo:@{NSLocalizedDescriptionKey: message}];
}

@end

#pragma mark - 小工具：从 XML 里取一个字段

@implementation EpubOPFPathParser

- (void)parser:(NSXMLParser *)parser
didStartElement:(NSString *)elementName
  namespaceURI:(NSString *)namespaceURI
 qualifiedName:(NSString *)qName
    attributes:(NSDictionary<NSString *, NSString *> *)attributeDict {
    if (self.fullPath.length) return;
    if ([elementName isEqualToString:@"rootfile"]) {
        self.fullPath = attributeDict[@"full-path"];
    }
}

@end

@implementation EpubOPFCoverParser

- (void)parser:(NSXMLParser *)parser
didStartElement:(NSString *)elementName
  namespaceURI:(NSString *)namespaceURI
 qualifiedName:(NSString *)qName
    attributes:(NSDictionary<NSString *, NSString *> *)attributeDict {
    // EPUB 3：<item properties="cover-image" href="..."/>
    if ([elementName isEqualToString:@"item"]) {
        NSString *properties = attributeDict[@"properties"] ?: @"";
        if (properties.length && [[properties componentsSeparatedByString:@" "] containsObject:@"cover-image"]) {
            self.coverHref = attributeDict[@"href"];
            return;
        }
        // EPUB 2：<meta name="cover" content="cover-id"/> + <item id="cover-id" href="..."/>
        if (self.coverItemId.length && [attributeDict[@"id"] isEqualToString:self.coverItemId]) {
            self.coverHref = attributeDict[@"href"];
        }
    } else if ([elementName isEqualToString:@"meta"]) {
        if ([attributeDict[@"name"] isEqualToString:@"cover"]) {
            self.coverItemId = attributeDict[@"content"];
        }
    } else if (self.title == nil && ([elementName isEqualToString:@"dc:title"] || [elementName isEqualToString:@"title"])) {
        self.titleBuffer = [NSMutableString string];
    }
}

- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)string {
    [self.titleBuffer appendString:string];
}

- (void)parser:(NSXMLParser *)parser
 didEndElement:(NSString *)elementName
  namespaceURI:(NSString *)namespaceURI
 qualifiedName:(NSString *)qName {
    if (self.titleBuffer && ([elementName isEqualToString:@"dc:title"] || [elementName isEqualToString:@"title"])) {
        NSString *title = [self.titleBuffer stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (title.length) self.title = title;
        self.titleBuffer = nil;
    }
}

@end
