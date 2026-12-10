
#import "EpubParser.h"
#import "GDataXMLNode.h"
#import "EpubCSS.h"
#import <CoreText/CoreText.h>
#import "NSMutableAttributedString+Add.h"
#import "NSString+UrlEncode.h"
#import "CTFunction.h"

static dispatch_queue_t parse_progress_serial_queue(){
    static dispatch_queue_t epub_parse_progress_serial_queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        epub_parse_progress_serial_queue = dispatch_queue_create("com.unknown.epub.progress.creation", DISPATCH_QUEUE_SERIAL);
    });
    return epub_parse_progress_serial_queue;
}


NSString *absolutePath(NSString *currentPath,NSString *relativePath){
    if ([relativePath hasPrefix:@"../"]) {
        NSArray *components = [relativePath componentsSeparatedByString:@"/"];
        NSMutableArray *componentArr = [NSMutableArray arrayWithArray:components];
        [componentArr removeObject:components.firstObject];
        relativePath = [NSString pathWithComponents:componentArr];
        NSString *lastPath = [currentPath stringByDeletingLastPathComponent];
        relativePath = [lastPath stringByAppendingPathComponent:relativePath];
    }else
        if ([relativePath hasPrefix:@"/"]) {
            NSArray *components = [relativePath componentsSeparatedByString:@"/"];
            NSMutableArray *componentArr = [NSMutableArray arrayWithArray:components];
            [componentArr removeObject:components.firstObject];
            relativePath = [NSString pathWithComponents:componentArr];
            relativePath = [NSString pathWithComponents:componentArr];
            relativePath = [currentPath stringByAppendingPathComponent:relativePath];
        }else{
            relativePath = [currentPath stringByAppendingPathComponent:relativePath];
        }
    return relativePath;
}


@implementation EpubPage{
    
}
#if 1
- (instancetype)init
{
    self = [super init];
    if (self) {
        _images = [NSMutableArray array];
    }
    return self;
}

- (void)dealloc{
    if (_frameRef) {
        CFRelease(_frameRef);
    }
}




#endif
@end


@implementation EpubTitleInfo

@end

@implementation EpubLinkInfo

@end

@implementation EpubImageInfo {
    CGSize _naturalSize;
}

- (void)setFilePath:(NSString *)filePath{
    _filePath = filePath;
    UIImage *image = [UIImage imageWithContentsOfFile:_filePath];
    _naturalSize = image.size;
    EpubReadStyle *readStyle = [EpubReadStyle sharedInstance];
    [self applySizeWithStyle:nil columnWidth:readStyle.columnWidth maxHeight:readStyle.showSize.height];
}

- (void)applySizeWithStyle:(EpubCSSStyle *)style columnWidth:(CGFloat)columnWidth maxHeight:(CGFloat)maxHeight{
    CGFloat naturalWidth = _naturalSize.width > 0 ? _naturalSize.width : 1;
    CGFloat naturalHeight = _naturalSize.height > 0 ? _naturalSize.height : 1;
    CGFloat ratio = naturalHeight / naturalWidth;

    if (columnWidth <= 0) columnWidth = naturalWidth;
    if (maxHeight <= 0) maxHeight = naturalHeight;

    // CSS 写的尺寸：百分比分别按一页的宽、高算；em 在 CSS 解析时已经按字号换算成 pt。
    // HTML 的 width/height 属性同样走这里。
    CGFloat cssWidth = 0;
    CGFloat cssHeight = 0;
    if (style) {
        cssWidth = style.widthPercent >= 0 ? style.widthPercent * columnWidth : style.width;
        cssHeight = style.heightPercent >= 0 ? style.heightPercent * maxHeight : style.height;
    }

    CGFloat width = 0;
    CGFloat height = 0;
    if (cssWidth > 0 && cssHeight > 0) {
        // 宽高都写了也要保持原图比例，取缩放得小的那个方向
        CGFloat scale = MIN(cssWidth / naturalWidth, cssHeight / naturalHeight);
        width = naturalWidth * scale;
        height = naturalHeight * scale;
    } else if (cssWidth > 0) {
        width = cssWidth;
        height = cssWidth * ratio;
    } else if (cssHeight > 0) {
        height = cssHeight;
        width = cssHeight / ratio;
    } else {
        // 书上没写尺寸：先按原图大小，放不下再等比缩小
        width = naturalWidth;
        height = naturalHeight;
    }

    // 等比缩到一页以内：不能超出一栏宽，也不能超出一页高
    if (width > columnWidth && width > 0) {
        height = height * columnWidth / width;
        width = columnWidth;
    }
    if (height > maxHeight && height > 0) {
        width = width * maxHeight / height;
        height = maxHeight;
    }

    _imageSize = CGSizeMake(MAX(width, 1), MAX(height, 1));
}

@end

/* Callbacks */
static void deallocCallback( void* ref ){
    // 与 CTRunDelegateCreate 处的 CFBridgingRetain 配对。
    // 原来这里把 ref 转成强引用局部变量再置 nil：ref 没被持有，图片信息先释放后，
    // ARC 对野指针 retain 就会崩（退出阅读页时必现）
    CFBridgingRelease(ref);
}
static CGFloat ascentCallback( void *ref ){
    EpubImageInfo *imageInfo = (__bridge EpubImageInfo *)ref;
    return imageInfo.imageSize.height/1.00;
}
static CGFloat descentCallback( void *ref ){
    //    ImageInfo *imageInfo = (__bridge ImageInfo *)ref;
    return 0.0f;
}
static CGFloat widthCallback( void* ref ){
    EpubImageInfo *imageInfo = (__bridge EpubImageInfo *)ref;
    return imageInfo.imageSize.width/1.00;
}

/// 一段文字在正文里的范围，以及按书里的 CSS 算出来的样式
@interface EpubTextRun : NSObject
@property (nonatomic, assign) NSRange range;
@property (nonatomic, strong) EpubCSSStyle *style;
@property (nonatomic, assign) BOOL isImage;
@end

@implementation EpubTextRun
@end

@implementation EpubContent{
    NSMutableString *_content;
    NSMutableArray<EpubTextRun *> *_textRuns;
    EpubCSSStyleSheet *_styleSheet;
    NSAttributedString *_attributedText;
    NSMutableArray *_titles;
    NSMutableArray *_images;
    NSMutableArray *_links;
    NSString *_title;
    NSArray *_pages;
    
    //记录富文本和分页各自是按哪套样式生成的，样式没变时直接复用缓存
    UIColor *_attributedTextColor;
    UIFont *_attributedTextFont;
    NSInteger _attributedLayout;
    UIColor *_pagesTextColor;
    UIFont *_pagesFont;
    NSInteger _pagesLayout;

    //解析时用的正文字号。CSS 里的 em、百分比都按它换算，字号一变就要重新解析
    CGFloat _parsedBaseFontSize;
}

/// 字号变了就按新字号重新解析正文：每段的字号是在解析时按 base font 算成绝对值的
- (void)reparseIfBaseFontSizeChanged{
    if (_textRuns == nil) return;  // 还没解析过，等第一次访问时自然按当前字号解析
    CGFloat base = [EpubReadStyle sharedInstance].font.pointSize;
    if (fabs(base - _parsedBaseFontSize) < 0.01) return;
    [self parseContent];
}

+ (instancetype)epubContentWithEpubChapter:(EpubChapter *)epubChapter{
    EpubContent *epubContent = [self new];
    epubContent.epubChapter = epubChapter;
    [epubContent parseContent];
    return epubContent;
}

- (NSString *)content{
    if (!_content) {
        [self parseContent];
    }
    return [_content copy];
}

- (NSArray<EpubImageInfo *> *)images{
    if (!_images) {
        [self parseContent];
    }
    return [_images copy];
}

- (NSArray<EpubLinkInfo *> *)links{
    if (!_links) {
        [self parseContent];
    }
    return [_links copy];
}

- (NSArray<EpubTitleInfo *> *)titles{
    if (!_titles) {
        [self parseContent];
    }
    return [_titles copy];
}

- (NSAttributedString *)attributedText{
    [self reparseIfBaseFontSizeChanged];
    EpubReadStyle *readStyle = [EpubReadStyle sharedInstance];
    if (!_attributedText || ![EpubReadStyle isSameFont:_attributedTextFont color:_attributedTextColor]
        || _attributedLayout != readStyle.layoutGeneration) {
        _attributedTextFont = readStyle.font;
        _attributedTextColor = readStyle.textColor;
        _attributedLayout = readStyle.layoutGeneration;
        _attributedText = [self parseAttributedText];
    }
    return _attributedText;
}

- (NSArray<EpubPage *> *)pages{
    [self reparseIfBaseFontSizeChanged];
    EpubReadStyle *readStyle = [EpubReadStyle sharedInstance];
    if (!_pages || ![EpubReadStyle isSameFont:_pagesFont color:_pagesTextColor]
        || _pagesLayout != readStyle.layoutGeneration) {
        _pagesFont = readStyle.font;
        _pagesTextColor = readStyle.textColor;
        _pagesLayout = readStyle.layoutGeneration;
        _pages = [self parsePages];
    }
    return _pages;
}

- (NSAttributedString *)parseAttributedText{
    NSString *content = _content;
    NSMutableAttributedString *attributedText = [[NSMutableAttributedString alloc] init];
    if (content == nil) return [attributedText copy];

    // 正文的默认样式，后面按书里的 CSS 逐段覆盖
    NSDictionary *attributes = [EpubReadStyle attributesForContent];
    [attributedText appendAttributedString:[[NSAttributedString alloc] initWithString:content attributes:attributes]];

    NSUInteger length = attributedText.length;
    for (EpubTextRun *run in _textRuns) {
        if (run.range.location + run.range.length > length) continue;
        [attributedText addAttributes:[self attributesForRun:run] range:run.range];
    }

    // 链接只改颜色和下划线，字号字体保留 CSS 的
    for (EpubLinkInfo *linkInfo in _links) {
        if (linkInfo.range.location + linkInfo.range.length > length) continue;
        NSDictionary *linkAttributes = @{
            NSForegroundColorAttributeName: [EpubReadStyle sharedInstance].linkColor,
            NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle),
        };
        [attributedText addAttributes:linkAttributes range:linkInfo.range];
    }

    // 图片：把占位字符换成固定大小的空位
    for (EpubImageInfo *imageInfo in _images) {
        @autoreleasepool {
            if (imageInfo.location >= (NSInteger)length) continue;
            [self refreshImageLayout:imageInfo];
            if (imageInfo.imageSize.width <= 0 || imageInfo.imageSize.height <= 0) continue;

            CTRunDelegateCallbacks callbacks;
            callbacks.version = kCTRunDelegateVersion1;
            callbacks.getAscent = ascentCallback;
            callbacks.getDescent = descentCallback;
            callbacks.getWidth = widthCallback;
            callbacks.dealloc = deallocCallback;

            CTRunDelegateRef delegate = CTRunDelegateCreate(&callbacks, (void *)CFBridgingRetain(imageInfo)); //设置代理；代理持有 imageInfo，在 deallocCallback 里释放
            NSDictionary *attrDictionaryDelegate =
            [NSDictionary dictionaryWithObjectsAndKeys:(__bridge id)delegate, (NSString*)kCTRunDelegateAttributeName,nil];
            [attributedText addAttributes:attrDictionaryDelegate range:NSMakeRange(imageInfo.location, 1)];
            //CTRunDelegateCreate 返回 +1 引用，属性字典已经持有它，这里释放创建时的引用
            CFRelease(delegate);
        }
    }

    return [attributedText copy];
}

/// 屏幕尺寸变了（旋转、展开折叠屏）以后，图片按新的栏宽重算
- (void)refreshImageLayout:(EpubImageInfo *)imageInfo{
    EpubReadStyle *readStyle = [EpubReadStyle sharedInstance];
    if (imageInfo.layoutGeneration == readStyle.layoutGeneration) return;
    [imageInfo applySizeWithStyle:imageInfo.layoutStyle
                      columnWidth:readStyle.columnWidth
                        maxHeight:readStyle.showSize.height];
    imageInfo.layoutGeneration = readStyle.layoutGeneration;
}

- (UIFont *)fontWithStyle:(EpubCSSStyle *)style fallbackSize:(CGFloat)fallback{
    CGFloat size = style.fontSize > 0 ? style.fontSize : fallback;
    size = MAX(size, 6);
    UIFont *font = nil;
    NSString *name = [self fontNameForFamily:style.fontFamily];
    if (name.length) font = [UIFont fontWithName:name size:size];
    if (font == nil) font = [UIFont systemFontOfSize:size];

    UIFontDescriptorSymbolicTraits traits = 0;
    if (style.bold) traits |= UIFontDescriptorTraitBold;
    if (style.italic) traits |= UIFontDescriptorTraitItalic;
    if (traits) {
        UIFontDescriptor *descriptor = [font.fontDescriptor fontDescriptorWithSymbolicTraits:traits];
        if (descriptor) font = [UIFont fontWithDescriptor:descriptor size:size];
    }
    return font;
}

/// CSS 里的字体名映射到系统自带字体，找不到就用系统字体
- (NSString *)fontNameForFamily:(NSString *)family{
    if (family.length == 0) return nil;
    NSString *lower = family.lowercaseString;
    if ([lower containsString:@"song"] || [lower containsString:@"宋"] || [lower containsString:@"ming"]) return @"Songti SC";
    if ([lower containsString:@"kai"] || [lower containsString:@"楷"]) return @"Kaiti SC";
    if ([lower containsString:@"hei"] || [lower containsString:@"黑"] || [lower containsString:@"yahei"]) return @"PingFang SC";
    if ([lower containsString:@"yuan"] || [lower containsString:@"圆"]) return @"Yuanti SC";
    if ([lower containsString:@"fang"] || [lower containsString:@"仿"]) return @"STFangsong";
    if ([lower containsString:@"mono"] || [lower containsString:@"courier"]) return @"Courier";
    if ([lower containsString:@"times"]) return @"TimesNewRomanPSMT";
    if ([lower containsString:@"georgia"]) return @"Georgia";
    if ([lower containsString:@"arial"] || [lower containsString:@"helvetica"]) return @"Helvetica";
    if ([lower isEqualToString:@"serif"]) return @"TimesNewRomanPSMT";
    if ([lower isEqualToString:@"sans-serif"]) return @"Helvetica";
    return family;
}

- (NSDictionary *)attributesForRun:(EpubTextRun *)run{
    EpubCSSStyle *style = run.style;
    CGFloat base = [EpubReadStyle sharedInstance].font.pointSize;
    UIFont *font = [self fontWithStyle:style fallbackSize:base];

    NSMutableParagraphStyle *paragraphStyle = [[NSMutableParagraphStyle alloc] init];
    paragraphStyle.alignment = style.textAlign != NSNotFound ? style.textAlign : NSTextAlignmentJustified;

    // CSS 的 line-height 是行高，NSLineSpacing 是行间距，换算一下
    CGFloat lineHeight = style.lineHeight > 0 ? style.lineHeight : font.lineHeight + 4;
    paragraphStyle.lineSpacing = MAX(0, lineHeight - font.lineHeight);
    paragraphStyle.firstLineHeadIndent = MAX(0, style.textIndent);
    paragraphStyle.paragraphSpacing = style.marginBottom > 0 ? style.marginBottom : 5;
    paragraphStyle.paragraphSpacingBefore = MAX(0, style.marginTop);

    NSMutableDictionary *attributes = [NSMutableDictionary dictionary];
    attributes[NSFontAttributeName] = font;
    attributes[NSForegroundColorAttributeName] = [EpubReadStyle textColorForCSSColor:style.color];
    attributes[NSParagraphStyleAttributeName] = paragraphStyle;
    attributes[NSKernAttributeName] = isnan(style.kern) ? @(1.5) : @(style.kern);
    if (style.underline) attributes[NSUnderlineStyleAttributeName] = @(NSUnderlineStyleSingle);
    if (style.strikethrough) attributes[NSStrikethroughStyleAttributeName] = @(NSUnderlineStyleSingle);
    return attributes;
}

- (void)parseContent{
    _parsedBaseFontSize = [EpubReadStyle sharedInstance].font.pointSize;
    _titles = [NSMutableArray array];
    _images = [NSMutableArray array];
    _content = [NSMutableString string];
    _links = [NSMutableArray array];
    _textRuns = [NSMutableArray array];

    NSData *xmlData = [[NSData alloc] initWithContentsOfFile:_epubChapter.contentPath];
    if (xmlData.length == 0) return;
    GDataXMLDocument *doc = [[GDataXMLDocument alloc] initWithData:xmlData options:0 error:nil];
    GDataXMLElement *rootElement = [doc rootElement];
    if (rootElement == nil) return;

    // 书的样式表：<style> 里的规则和 <link rel="stylesheet"> 指向的文件
    NSMutableString *css = [NSMutableString string];
    [self collectStylesInElement:rootElement into:css];
    _styleSheet = [[EpubCSSStyleSheet alloc] initWithCSSString:css];

    GDataXMLElement *body = [self firstElementNamed:@"body" inElement:rootElement];
    GDataXMLElement *startElement = body ?: rootElement;
    NSArray *ancestors = body ? @[rootElement] : @[];
    [self renderElement:startElement ancestorStack:ancestors];

    // 结尾多余的换行会让最后一页多出一个空行
    while ([_content hasSuffix:@"\n\n"]) {
        [_content deleteCharactersInRange:NSMakeRange(_content.length - 1, 1)];
    }
}

static NSSet *EpubBlockElements(void) {
    static NSSet *set;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        set = [NSSet setWithObjects:@"address", @"article", @"aside", @"blockquote", @"body", @"center",
                @"dd", @"div", @"dl", @"dt", @"figcaption", @"figure", @"footer", @"form", @"h1", @"h2",
                @"h3", @"h4", @"h5", @"h6", @"header", @"hr", @"li", @"main", @"nav", @"ol", @"p", @"pre",
                @"section", @"table", @"tbody", @"td", @"tfoot", @"th", @"thead", @"tr", @"ul", nil];
    });
    return set;
}

/// 标签名去命名空间前缀、转小写
- (NSString *)normalizedName:(NSString *)name{
    NSString *lower = name.lowercaseString;
    if (lower.length == 0) return @"";
    NSRange colon = [lower rangeOfString:@":"];
    return colon.location == NSNotFound ? lower : [lower substringFromIndex:colon.location + 1];
}

- (BOOL)contentEndsWithNewline{
    return _content.length == 0 || [_content hasSuffix:@"\n"];
}

- (GDataXMLElement *)firstElementNamed:(NSString *)name inElement:(GDataXMLElement *)element{
    for (GDataXMLNode *node in element.children) {
        if (node.kind != GDataXMLElementKind) continue;
        GDataXMLElement *child = (GDataXMLElement *)node;
        if ([[self normalizedName:child.name] isEqualToString:name]) return child;
        GDataXMLElement *found = [self firstElementNamed:name inElement:child];
        if (found) return found;
    }
    return nil;
}

- (void)collectStylesInElement:(GDataXMLElement *)element into:(NSMutableString *)css{
    NSString *chapterDir = _epubChapter.contentPath.stringByDeletingLastPathComponent;
    for (GDataXMLNode *node in element.children) {
        if (node.kind != GDataXMLElementKind) continue;
        GDataXMLElement *child = (GDataXMLElement *)node;
        NSString *name = [self normalizedName:child.name];
        if ([name isEqualToString:@"style"]) {
            NSString *text = child.stringValue;
            if (text.length) [css appendFormat:@"\n%@\n", text];
        } else if ([name isEqualToString:@"link"]) {
            NSString *rel = [[child attributeForName:@"rel"] stringValue].lowercaseString;
            NSString *type = [[child attributeForName:@"type"] stringValue].lowercaseString;
            if ([rel isEqualToString:@"stylesheet"] || [type isEqualToString:@"text/css"]) {
                NSString *href = [[child attributeForName:@"href"] stringValue];
                href = [[href componentsSeparatedByString:@"#"] firstObject];
                if (href.length) {
                    NSString *path = absolutePath(chapterDir, href.URLDecoded);
                    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
                    if (text.length == 0) {
                        // 有些书的样式表不是 UTF-8
                        NSData *data = [NSData dataWithContentsOfFile:path];
                        if (data.length) text = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
                    }
                    if (text.length) [css appendFormat:@"\n%@\n", text];
                }
            }
        }
        [self collectStylesInElement:child into:css];
    }
}

- (void)renderElement:(GDataXMLElement *)element ancestorStack:(NSArray *)ancestors{
    NSString *name = [self normalizedName:element.name];
    if (name.length == 0) return;
    static NSSet *ignored;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        ignored = [NSSet setWithObjects:@"head", @"title", @"script", @"style", @"meta", @"link", @"base", nil];
    });
    if ([ignored containsObject:name]) return;

    NSArray *stack = [ancestors arrayByAddingObject:element];
    CGFloat baseFontSize = [EpubReadStyle sharedInstance].font.pointSize;
    EpubCSSStyle *style = [_styleSheet styleForElementStack:stack baseFontSize:baseFontSize];
    if (style.display == EpubCSSDisplayNone) return;

    if ([name isEqualToString:@"img"] || [name isEqualToString:@"image"]) {
        [self appendImageElement:element style:style];
        return;
    }
    if ([name isEqualToString:@"br"]) {
        [_content appendString:@"\n"];
        return;
    }
    if ([name isEqualToString:@"hr"]) {
        [self endParagraph];
        return;
    }

    NSInteger titleLevel = 0;
    if (name.length == 2 && [name characterAtIndex:0] == 'h') {
        unichar digit = [name characterAtIndex:1];
        if (digit >= '1' && digit <= '6') titleLevel = digit - '0';
    }

    BOOL block = [EpubBlockElements() containsObject:name] || style.display == EpubCSSDisplayBlock;
    if (block && _content.length > 0 && ![self contentEndsWithNewline]) {
        [_content appendString:@"\n"];
    }

    NSString *href = [name isEqualToString:@"a"] ? [[element attributeForName:@"href"] stringValue] : nil;
    NSInteger linkStart = href.length ? (NSInteger)_content.length : -1;
    NSInteger titleStart = titleLevel ? (NSInteger)_content.length : -1;

    // 书上没写的地方沿用原来的排版习惯：正文首行缩进两字、标题居中加粗、两端对齐
    [self applyDefaultParagraphStyle:style name:name titleLevel:titleLevel];

    for (GDataXMLNode *node in element.children) {
        if (node.kind == GDataXMLTextKind) {
            [self appendText:node.stringValue style:style];
        } else if (node.kind == GDataXMLElementKind) {
            [self renderElement:(GDataXMLElement *)node ancestorStack:stack];
        }
    }

    if (linkStart >= 0 && (NSInteger)_content.length > linkStart) {
        EpubLinkInfo *linkInfo = [[EpubLinkInfo alloc] init];
        linkInfo.range = NSMakeRange(linkStart, _content.length - linkStart);
        NSString *chapterDir = _epubChapter.contentPath.stringByDeletingLastPathComponent;
        NSString *target = [[href componentsSeparatedByString:@"#"] firstObject];
        linkInfo.redirectionURL = target.length ? absolutePath(chapterDir, target.URLDecoded)
                                                : _epubChapter.contentPath;
        [_links addObject:linkInfo];
    }

    if (titleStart >= 0) {
        NSString *title = [[element stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (title.length) {
            EpubTitleInfo *titleInfo = [[EpubTitleInfo alloc] init];
            titleInfo.range = NSMakeRange(titleStart, _content.length - titleStart);
            titleInfo.size = titleLevel;
            [_titles addObject:titleInfo];
            if (!_title) _title = title;
        }
    }

    if (block) [self endParagraph];
}

- (void)endParagraph{
    if (_content.length > 0 && ![self contentEndsWithNewline]) {
        [_content appendString:@"\n"];
    }
}

/// HTML 里的空白折叠成一个空格
- (NSString *)collapseWhitespace:(NSString *)text{
    NSMutableString *out = [NSMutableString stringWithCapacity:text.length];
    BOOL lastWasSpace = NO;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        BOOL isSpace = [[NSCharacterSet whitespaceAndNewlineCharacterSet] characterIsMember:c];
        if (isSpace) {
            if (!lastWasSpace) [out appendString:@" "];
            lastWasSpace = YES;
        } else {
            [out appendFormat:@"%C", c];
            lastWasSpace = NO;
        }
    }
    return out;
}

- (void)appendText:(NSString *)rawText style:(EpubCSSStyle *)style{
    NSString *text = [self collapseWhitespace:rawText];
    if (text.length == 0) return;
    // 段落开头的空格没有意义（源码里的缩进）
    if ([self contentEndsWithNewline] && [text hasPrefix:@" "]) {
        text = [text substringFromIndex:1];
    }
    if (text.length == 0) return;

    NSRange range = NSMakeRange(_content.length, text.length);
    [_content appendString:text];

    EpubTextRun *run = [[EpubTextRun alloc] init];
    run.range = range;
    run.style = [style copy];
    [_textRuns addObject:run];
}

- (void)applyDefaultParagraphStyle:(EpubCSSStyle *)style name:(NSString *)name titleLevel:(NSInteger)titleLevel{
    CGFloat base = [EpubReadStyle sharedInstance].font.pointSize;
    BOOL heading = titleLevel > 0;
    if (heading && !style.fontSizeExplicit) {
        static const CGFloat extra[] = {5, 3, 1, 0, 0, 0};
        style.fontSize = base + (titleLevel >= 1 && titleLevel <= 6 ? extra[titleLevel - 1] : 0);
    }
    if (heading && !style.boldExplicit) {
        style.bold = YES;
    }
    if (style.textAlign == NSNotFound) {
        style.textAlign = heading ? NSTextAlignmentCenter : NSTextAlignmentJustified;
    }
    if (style.textIndent < 0) {
        BOOL noIndent = heading || style.textAlign == NSTextAlignmentCenter ||
                        [@[@"div", @"blockquote", @"li", @"td", @"body"] containsObject:name];
        style.textIndent = noIndent ? 0 : base * 2;
    }
}

- (void)appendImageElement:(GDataXMLElement *)element style:(EpubCSSStyle *)style{
    NSString *src = [[element attributeForName:@"src"] stringValue];
    if (src.length == 0) src = [[element attributeForName:@"xlink:href"] stringValue];
    if (src.length == 0) src = [[element attributeForName:@"href"] stringValue];
    if (src.length == 0) return;

    NSString *chapterDir = _epubChapter.contentPath.stringByDeletingLastPathComponent;
    NSString *path = absolutePath(chapterDir, src.URLDecoded);
    UIImage *image = [UIImage imageWithContentsOfFile:path];
    if (image == nil) return;

    // HTML 的 width/height 属性在 CSS 没写尺寸时生效
    EpubCSSStyle *imageStyle = [style copy];
    NSString *widthAttr = [[element attributeForName:@"width"] stringValue];
    NSString *heightAttr = [[element attributeForName:@"height"] stringValue];
    NSMutableString *declarations = [NSMutableString string];
    if (widthAttr.length && imageStyle.width <= 0 && imageStyle.widthPercent < 0) {
        [declarations appendFormat:@"width:%@;", widthAttr];
    }
    if (heightAttr.length && imageStyle.height <= 0 && imageStyle.heightPercent < 0) {
        [declarations appendFormat:@"height:%@;", heightAttr];
    }
    if (declarations.length) {
        [_styleSheet applyDeclarationString:declarations toStyle:imageStyle baseStyle:nil];
    }

    EpubReadStyle *readStyle = [EpubReadStyle sharedInstance];
    EpubImageInfo *imageInfo = [[EpubImageInfo alloc] init];
    imageInfo.filePath = path;
    imageInfo.layoutStyle = imageStyle;
    imageInfo.layoutGeneration = readStyle.layoutGeneration;
    [imageInfo applySizeWithStyle:imageStyle columnWidth:readStyle.columnWidth maxHeight:readStyle.showSize.height];
    imageInfo.location = _content.length;
    [_images addObject:imageInfo];

    // 图片独占一行：先换行，否则图片会接在文字行尾，被挤到栏外、和正文重叠
    if (_content.length > 0 && [_content characterAtIndex:_content.length - 1] != '\n') {
        [_content appendString:@"\n"];
    }
    // 图片在正文里占一个字符，排版时换成固定大小的空位；同时记一条样式，让居中等段落属性生效
    NSRange range = NSMakeRange(_content.length, 1);
    [_content appendString:@"\1\n"];

    EpubCSSStyle *runStyle = [style copy];
    // 图片默认居中，和浏览器里块级图片的表现一致
    if (runStyle.textAlign == NSNotFound) runStyle.textAlign = NSTextAlignmentCenter;
    runStyle.textIndent = 0;
    imageInfo.textAlignment = runStyle.textAlign;
    EpubTextRun *run = [[EpubTextRun alloc] init];
    run.range = range;
    run.style = runStyle;
    run.isImage = YES;
    [_textRuns addObject:run];
}

- (NSArray<EpubPage *> *)parsePages{

    NSMutableArray *pageArray = [NSMutableArray array];

    EpubReadStyle *readStyle = [EpubReadStyle sharedInstance];

    // 一个 EpubPage 只排一栏。宽屏时由 EpubView 把相邻两页并排画出来（左边一页、右边接下一   页），
    // 翻页一次跨两页。不能把两个矩形塞进同一个 CTFrame 的路径里：CoreText 会把每一行铺满整条
    // 宽度、在栏距处留个洞，看上去就是一行横穿左右两栏。
    CGFloat pageWidth = readStyle.columnWidth;
    CGRect pageRect = CGRectMake(16, 40, pageWidth, readStyle.showSize.height);

    //只取一次富文本，避免循环里反复访问属性
    NSAttributedString *attributedText = self.attributedText;
    CTFramesetterRef framesetter = CTFramesetterCreateWithAttributedString((CFAttributedStringRef)attributedText);
    NSInteger textPos = 0;
    NSInteger page = 0;

    while (textPos < [attributedText length]) {

        CGMutablePathRef path = CGPathCreateMutable();
        CGPathAddRect(path, NULL, pageRect);

        //use the column path
        CTFrameRef frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(textPos, 0), path, NULL);
        CFRange frameRange = CTFrameGetVisibleStringRange(frame);
        if (frameRange.length <= 0) {
            // 排不下任何内容时退出，否则 textPos 不前进会死循环
            CFRelease(frame);
            CFRelease(path);
            break;
        }


        EpubPage *pageModel = [[EpubPage alloc]init];
        pageModel.epubContent = self;
        pageModel.currentPage = page;
        pageModel.frameRef = frame;
        pageModel.range = NSMakeRange(frameRange.location, frameRange.length);
        pageModel.attributeText = [attributedText attributedSubstringFromRange:pageModel.range];
        [self attachImagesWithEpubPage:pageModel];

        EpubPage *lastPage = pageArray.lastObject;
        if (lastPage) {
            pageModel.lastPage = lastPage;
            lastPage.nextPage = pageModel;
        }
        [pageArray addObject:pageModel];

        textPos += frameRange.length;
        page++;

        CFRelease(path);

    }
    CFRelease(framesetter);
    return [pageArray copy];
}

- (void)attachImagesWithEpubPage:(EpubPage *)pageModel{

    if (!self.images.count) {
        return;
    }

    //CTLine数组
    NSArray *lines = (NSArray *)CTFrameGetLines(pageModel.frameRef);
    NSUInteger lineCount = lines.count;
    if (lineCount == 0) {
        return;
    }

    CGPoint origins[lineCount];
    CTFrameGetLineOrigins(pageModel.frameRef, CFRangeMake(0, 0), origins);

    EpubReadStyle *readStyle = [EpubReadStyle sharedInstance];
    // 和 parsePages 用同一套尺寸：一页就是一栏，图片左右边界才对得上
    CGFloat columnWidth = readStyle.columnWidth;
    CGFloat viewHeight = readStyle.showSize.height + 80;

    for (EpubImageInfo *imageInfo in self.images) {
        NSInteger imgLocation = imageInfo.location;
        if (imgLocation < (NSInteger)pageModel.range.location
            || imgLocation >= (NSInteger)NSMaxRange(pageModel.range)) {
            continue;
        }

        for (NSUInteger lineIndex = 0; lineIndex < lineCount; lineIndex++) {
            CTLineRef line = (__bridge CTLineRef)lines[lineIndex];
            CFRange lineRange = CTLineGetStringRange(line);
            if (!CFRangeContainsLocation(lineRange, imgLocation)) {
                continue;
            }
            NSArray *runs = (NSArray *)CTLineGetGlyphRuns(line);
            for (id runObj in runs) {
                CTRunRef run = (__bridge CTRunRef)runObj;
                CFRange runRange = CTRunGetStringRange(run);
                if (!CFRangeContainsLocation(runRange, imgLocation)) {
                    continue;
                }

                CGFloat ascent = 0;
                CGFloat descent = 0;
                CGFloat runWidth = CTRunGetTypographicBounds(run, CFRangeMake(0, 0), &ascent, &descent, NULL);

                // 图片这一行只有一个占位字符，CoreText 算行宽时会当成 0，
                // 居中对齐时还会把 origin.x 挪半个栏宽，
                // 所以横向位置不能拿 origin.x 推，只能按一栏的边界和 text-align 自己算。
                CGFloat columnLeft = 16;

                // 图片不能超出一页，否则会被裁掉
                CGFloat imageWidth = MIN(runWidth, columnWidth);
                CGFloat imageX = columnLeft;
                if (imageInfo.textAlignment == NSTextAlignmentCenter) {
                    imageX = columnLeft + (columnWidth - imageWidth) / 2.0;
                } else if (imageInfo.textAlignment == NSTextAlignmentRight) {
                    imageX = columnLeft + columnWidth - imageWidth;
                }

                // 行位置（origin）在 frame 坐标里，原点在文字区域左下角、y 向上；
                // 这里统一换成视图坐标（左上角为原点、y 向下），绘制时就不用再倒一次
                CGFloat baselineY = viewHeight - (40 + origins[lineIndex].y);

                CGRect imageFrame = CGRectMake(imageX, baselineY - ascent,
                                               imageWidth, ascent + descent);
                imageInfo.imgFrame = imageFrame;
                [pageModel.images addObject:imageInfo];
                break;
            }
            break;
        }
    }
}

@end

@interface EpubChapter()



@end

@implementation EpubChapter{
    
}

-(EpubContent *)epubContent{
    if (!_epubContent) {
        _epubContent = [self parseEpubContent];
    }
    return _epubContent;
}

- (EpubContent *)parseEpubContent{
    if (_epubContent) {
        return _epubContent;
    }
    return [EpubContent epubContentWithEpubChapter:self];;
}


@end

@implementation EpubCatalog


@end




@implementation EpubParser

- (EpubCatalog *)parseToCatalogWithRootPath:(NSString *)rootPath{
    EpubCatalog *catalog = [[EpubCatalog alloc]init];
    catalog.rootPath = rootPath;
    catalog.opfPath = [self getOpfPathWithRootPath:rootPath];
    catalog.menifestItems = [self parseToManifestWithCatalog:catalog];
    catalog.chapters = [self parseToOrderChaptersWithCatalog:catalog];
    [self parseToDirectoryTreesWithEpubCatalog:catalog];
    _epubCatalog = catalog;
    return catalog;
}

- (void)parseToDirectoryTreesWithEpubCatalog:(EpubCatalog *)catalog{
    NSString *ncxPath = [self getNcxPathWithCatalog:catalog];
    catalog.ncxPath = ncxPath;
    
    NSData *xmlData = [[NSData alloc] initWithContentsOfFile:ncxPath];
    //使用NSData对象初始化
    GDataXMLDocument *doc = [[GDataXMLDocument alloc] initWithData:xmlData  options:0 error:nil];
    //获取根节点
    GDataXMLElement *rootElement = [doc rootElement];
    //获取根节点下的节点
    NSArray *elements = rootElement.children;
    
//    EpubCatalog *catalog = [[EpubCatalog alloc]init];

    for (GDataXMLElement *ele in elements) {
        if ([ele.localName isEqualToString:@"docTitle"]) {
            catalog.bookName = ele.stringValue;
            continue;
        }
        if ([ele.localName isEqualToString:@"docAuthor"]) {
            catalog.bookAuthor = ele.stringValue;
            continue;
        }
        if ([ele.localName isEqualToString:@"navMap"]) {
            NSMutableArray *directory_trees = [NSMutableArray array];
            NSMutableArray *chapters_order = [NSMutableArray array];
            NSArray *navElements = ele.children;
            for (GDataXMLElement *navElement in navElements) {
                EpubChapter *chapter = [self parseToContentWithNavPoint:navElement epubCatalog:catalog hierarchy:0 chapters_order:chapters_order];
                if (chapter) {
                    [directory_trees addObject:chapter];
                    [chapters_order addObject:chapter];
                }
            }
            catalog.directory_trees = directory_trees;
            catalog.chapters_order = chapters_order;
            continue;
        }
    }
}

- (NSString *)getNcxPathWithCatalog:(EpubCatalog *)catalog{
    NSString *opfPath = catalog.opfPath?:[self getOpfPathWithRootPath:catalog.rootPath];
    NSData *xmlData = [[NSData alloc] initWithContentsOfFile:opfPath];
    //使用NSData对象初始化
    GDataXMLDocument *doc = [[GDataXMLDocument alloc] initWithData:xmlData  options:0 error:nil];
    //获取根节点
    GDataXMLElement *rootElement = [doc rootElement];
    GDataXMLElement *manifest = [rootElement elementsForLocalName:@"manifest" URI:rootElement.URI].firstObject;
    NSArray *items = [manifest elementsForLocalName:@"item" URI:manifest.URI];
    
    NSString *ncxPath = nil;
    for (GDataXMLElement *item in items) {//href
        if ([[[item attributeForName:@"media-type"] stringValue] isEqualToString:@"application/x-dtbncx+xml"]) {
            ncxPath = [[item attributeForName:@"href"] stringValue];
            return [opfPath.stringByDeletingLastPathComponent stringByAppendingPathComponent:ncxPath];
        }
    }
    
    return ncxPath;
}


- (NSString *)getOpfPathWithRootPath:(NSString *)rootPath{
    NSString *path = [NSString stringWithFormat:@"%@/META-INF/container.xml",rootPath];
    
    NSData *xmlData = [[NSData alloc] initWithContentsOfFile:path];
    //    使用NSData对象初始化
    GDataXMLDocument *doc = [[GDataXMLDocument alloc] initWithData:xmlData  options:0 error:nil];
    //获取根节点
    GDataXMLElement *rootElement = [doc rootElement];
    
    GDataXMLElement *rootfiles = [[rootElement elementsForLocalName:@"rootfiles" URI:rootElement.URI] firstObject];
    NSString *opfPath = nil;
    for (GDataXMLElement *rootfile in rootfiles.children) {
        if ([[[rootfile attributeForName:@"media-type"] stringValue] isEqualToString:@"application/oebps-package+xml"]) {
            opfPath = [[rootfile attributeForName:@"full-path"] stringValue];
            break;
        }
    }
    return [rootPath stringByAppendingPathComponent:opfPath];
}


- (EpubChapter *)parseToContentWithNavPoint:(GDataXMLElement *)navPoint epubCatalog:(EpubCatalog *)catalog hierarchy:(NSInteger)hierarchy chapters_order:(NSMutableArray *)chapters_order{
    
    EpubChapter *chapter = nil;
//    NSString *contentPathId = [[navPoint attributeForName:@"id"] stringValue];
    NSString *src = [[[navPoint elementsForName:@"content"].firstObject attributeForName:@"src"] stringValue];
//    NSInteger playOrder = [[[navPoint attributeForName:@"playOrder"] stringValue] integerValue];
    NSString *ncxPath = catalog.ncxPath;
    NSString *chapterLastPath = [ncxPath stringByDeletingLastPathComponent];
    src = absolutePath(chapterLastPath, src);
    for (EpubChapter *subchapter in catalog.chapters) {
        
        if ([subchapter.contentPath isEqualToString:src]) {
            chapter = subchapter;
            break;
        }
    }
    
    
    
    if (!chapter) {
        return chapter;
    }
//    EpubChapter *chapter = [[EpubChapter alloc]init];
    chapter.hierarchy = hierarchy;
    chapter.epubCatalog = catalog;

    GDataXMLElement *navLabel = [navPoint elementsForName:@"navLabel"].lastObject;
    chapter.title = navLabel.stringValue;
    
    NSMutableArray<EpubChapter *> *subTitles = [NSMutableArray array];
    NSArray *subNavElements = [navPoint elementsForName:@"navPoint"];
    if(subNavElements.count){
        for (GDataXMLElement *subNavElement in subNavElements) {
            EpubChapter *subChapter = [self parseToContentWithNavPoint:subNavElement epubCatalog:catalog hierarchy:hierarchy+1 chapters_order:chapters_order];
            subChapter.parentChapter = chapter;
            if (subChapter) {
                [subTitles addObject:subChapter];
                [chapters_order addObject:subChapter];
            }
        }
    }
    chapter.subchapters = [subTitles copy];
    return chapter;
}

- (EpubChapter *)parseToChapterWithNavElement:(GDataXMLElement *)navElement epubCatalog:(EpubCatalog *)catalog hierarchy:(NSInteger)hierarchy{
    EpubChapter *chapter = [[EpubChapter alloc]init];
    chapter.hierarchy = hierarchy;
    chapter.epubCatalog = catalog;
    chapter.contentPathId = [[navElement attributeForName:@"id"] stringValue];
    chapter.playOrder = [[navElement attributeForName:@"playOrder"] stringValue].integerValue;
    GDataXMLElement *navLabel = [navElement elementsForName:@"navLabel"].lastObject;
    chapter.title = navLabel.stringValue;
    GDataXMLElement *content = [navElement elementsForName:@"content"].lastObject;
    
    chapter.contentPath = [[content attributes].lastObject stringValue];
    
    
    NSMutableArray<EpubChapter *> *subTitles = [NSMutableArray array];
    NSArray *subNavElements = [navElement elementsForName:@"navPoint"];
    if(subNavElements.count){
        for (GDataXMLElement *subNavElement in subNavElements) {
            EpubChapter *subChapter = [self parseToChapterWithNavElement:subNavElement epubCatalog:catalog hierarchy:hierarchy+1];
            subChapter.parentChapter = chapter;
            [subTitles addObject:subChapter];
        }
    }
    chapter.subchapters = [subTitles copy];
    return chapter;
}



- (NSArray<EpubChapter *> *)parseToOrderChaptersWithCatalog:(EpubCatalog *)catalog{
    NSArray *epubManifestArray = catalog.menifestItems.count?catalog.menifestItems:[self parseToManifestWithOpfPath:catalog.opfPath];
    NSMutableArray *chapterArray = [NSMutableArray array];
    NSMutableDictionary *pathDictionay = [[NSMutableDictionary alloc]init];
    NSData *xmlData = [[NSData alloc] initWithContentsOfFile:catalog.opfPath];
    //使用NSData对象初始化
    GDataXMLDocument *doc = [[GDataXMLDocument alloc] initWithData:xmlData  options:0 error:nil];
    //获取根节点
    GDataXMLElement *rootElement = [doc rootElement];
    GDataXMLElement *spine = [rootElement elementsForLocalName:@"spine" URI:rootElement.URI].firstObject;
    NSArray *itemrefs = [spine elementsForLocalName:@"itemref" URI:spine.URI];
    NSInteger playOrder = 0;
    for (GDataXMLElement *itemref in itemrefs) {
        
        NSString *contentPathId = [[itemref attributeForName:@"idref"] stringValue];
        EpubChapter *epubChapter = nil;
        
        for (EpubChapter *epubManifest in epubManifestArray) {
            if ([contentPathId isEqualToString:epubManifest.contentPathId]) {
                epubChapter = epubManifest;
                epubChapter.playOrder = playOrder++;
                break;
            }
        }
        
        EpubChapter *lastEpubChapter = chapterArray.lastObject;
        if (lastEpubChapter) {
            epubChapter.lastChapter = lastEpubChapter;
            lastEpubChapter.nextChapter = epubChapter;
        }
        if (epubChapter) {
            [chapterArray addObject:epubChapter];
            NSString *key = [NSString stringWithFormat:@"%ld",epubChapter.contentPath.hash];
            [pathDictionay setValue:epubChapter forKey:key];
        }
    }
    
    catalog.pathDictionary = [pathDictionay copy];
    
    return [chapterArray copy];
}



- (NSArray<EpubChapter *> *)parseToManifestWithCatalog:(EpubCatalog *)catalog{
    NSString *opfLastPath = catalog.opfPath.stringByDeletingLastPathComponent;
    NSMutableArray *epubManifestArray = [NSMutableArray array];
    NSData *xmlData = [[NSData alloc] initWithContentsOfFile:catalog.opfPath];
    //使用NSData对象初始化
    GDataXMLDocument *doc = [[GDataXMLDocument alloc] initWithData:xmlData  options:0 error:nil];
    //获取根节点
    GDataXMLElement *rootElement = [doc rootElement];
    GDataXMLElement *manifest = [rootElement elementsForLocalName:@"manifest" URI:rootElement.URI].firstObject;
    NSArray *items = [manifest elementsForLocalName:@"item" URI:manifest.URI];
    for (GDataXMLElement *item in items) {
        if ([[[item attributeForName:@"media-type"] stringValue] isEqualToString:@"application/xhtml+xml"]) {
            EpubChapter *epubManifest = [[EpubChapter alloc]init];
            epubManifest.epubCatalog = catalog;
            NSString *contentPath = [[item attributeForName:@"href"] stringValue];
            epubManifest.contentPath = [opfLastPath stringByAppendingPathComponent:contentPath];
            epubManifest.contentPathId = [[item attributeForName:@"id"] stringValue];
            [epubManifestArray addObject:epubManifest];
        }
    }
    
    return [epubManifestArray copy];
}

- (NSArray<EpubChapter *> *)parseToManifestWithOpfPath:(NSString *)opfPath{
    NSString *opfLastPath = opfPath.stringByDeletingLastPathComponent;
    NSMutableArray *epubManifestArray = [NSMutableArray array];
    NSData *xmlData = [[NSData alloc] initWithContentsOfFile:opfPath];
    //使用NSData对象初始化
    GDataXMLDocument *doc = [[GDataXMLDocument alloc] initWithData:xmlData  options:0 error:nil];
    //获取根节点
    GDataXMLElement *rootElement = [doc rootElement];
    GDataXMLElement *manifest = [rootElement elementsForLocalName:@"manifest" URI:rootElement.URI].firstObject;
    NSArray *items = [manifest elementsForLocalName:@"item" URI:manifest.URI];
    for (GDataXMLElement *item in items) {
        if ([[[item attributeForName:@"media-type"] stringValue] isEqualToString:@"application/xhtml+xml"]) {
            EpubChapter *epubManifest = [[EpubChapter alloc]init];
            NSString *contentPath = [[item attributeForName:@"href"] stringValue];
            epubManifest.contentPath = [opfLastPath stringByAppendingPathComponent:contentPath];
            epubManifest.contentPathId = [[item attributeForName:@"id"] stringValue];
            [epubManifestArray addObject:epubManifest];
        }
    }
    
    return [epubManifestArray copy];
}

- (void)parseProgressCompletion:(void(^)(NSInteger totalLength))completion{
    dispatch_async(parse_progress_serial_queue(), ^{
        NSInteger totalLength = 0;
        for (EpubChapter *chapter in _epubCatalog.chapters) {
            @autoreleasepool {
                EpubContent *epubContent = chapter.parseEpubContent;
                chapter.rangeInTotal = NSMakeRange(totalLength, epubContent.content.length);
                totalLength += epubContent.content.length;
            }
        }
        _epubCatalog.totalLength = totalLength;
        dispatch_async(dispatch_get_main_queue(), ^{
            !completion?:completion(totalLength);
        });
    });
}

#pragma mark - 以下方法暂时废弃
#if 0

//获取.opf中的.ncx路径
- (NSString *)getNcxPathWithRootPath:(NSString *)rootPath{
    NSString *opfPath = [self getOpfPathWithRootPath:rootPath];
    opfPath = [NSString stringWithFormat:@"%@/%@",rootPath,opfPath];
    //获取工程目录的opf文件
    NSData *xmlData = [[NSData alloc] initWithContentsOfFile:opfPath];
    //使用NSData对象初始化
    GDataXMLDocument *doc = [[GDataXMLDocument alloc] initWithData:xmlData  options:0 error:nil];
    //获取根节点
    GDataXMLElement *rootElement = [doc rootElement];
    //获取根节点下的节点
    GDataXMLElement *manifest = [[rootElement elementsForLocalName:@"manifest" URI:rootElement.URI] lastObject];
    
    NSArray *items = [manifest elementsForLocalName:@"item" URI:rootElement.URI];
    
    NSString *ncxPath = nil;
    for (GDataXMLElement *item in items) {//href
        if ([[[item attributeForName:@"media-type"] stringValue] isEqualToString:@"application/x-dtbncx+xml"]) {
            ncxPath = [[item attributeForName:@"href"] stringValue];
            return [opfPath.stringByDeletingLastPathComponent stringByAppendingPathComponent:ncxPath];
        }
    }
    
    return ncxPath;
}

//解析epub里面的html文件中的文字和图片
- (EpubContent *)parseToContentWithEpubChapter:(EpubChapter *)epubChapter rootPath:(NSString *)rootPath{
    NSString *filePath = [NSString stringWithFormat:@"%@/%@",rootPath,epubChapter.contentPath];
    //获取工程目录的xml文件
    NSData *xmlData = [[NSData alloc] initWithContentsOfFile:filePath];
    
    //使用NSData对象初始化
    GDataXMLDocument *doc = [[GDataXMLDocument alloc] initWithData:xmlData  options:0 error:nil];
    
    //获取根节点
    GDataXMLElement *rootElement = [doc rootElement];
    
    //获取根节点下的节点
    GDataXMLElement *content = rootElement.children.lastObject;
    NSArray *eles = content.children;
    
    EpubContent *epubContent = [[EpubContent alloc]init];
    epubContent.epubChapter = epubChapter;
    for (GDataXMLElement *ele in eles) {
        [self parseWithEpubContent:epubContent xmlElement:ele];
    }
    return epubContent;
}

- (NSArray<EpubChapter *> *)parseToOrderChaptersWithEpubCatalog:(EpubCatalog *)epubCatalog{
    
    NSArray *menifestItems = epubCatalog.menifestItems;
    NSMutableArray *chapterArray = [NSMutableArray array];
    //获取工程目录的opf文件
    NSData *xmlData = [[NSData alloc] initWithContentsOfFile:epubCatalog.opfPath];
    //使用NSData对象初始化
    GDataXMLDocument *doc = [[GDataXMLDocument alloc] initWithData:xmlData  options:0 error:nil];
    //获取根节点
    GDataXMLElement *rootElement = [doc rootElement];
    //获取根节点下的节点
    GDataXMLElement *spine = [[rootElement elementsForName:@"spine"] lastObject];
    NSArray *itemrefs = [spine elementsForName:@"itemref"];
    NSInteger playOrder = 0;
    for (GDataXMLElement *itemref in itemrefs) {
        EpubChapter *epubChapter = [[EpubChapter alloc]init];
        epubChapter.playOrder = playOrder++;
        epubChapter.contentPathId = [[itemref attributeForName:@"idref"] stringValue];
        for (EpubChapter *epubManifest in menifestItems) {
            if ([epubChapter.contentPathId isEqualToString:epubManifest.contentPathId]) {
                epubChapter.contentPath = epubManifest.contentPath;
                break;
            }
        }
        
        EpubChapter *lastEpubChapter = chapterArray.lastObject;
        if (lastEpubChapter) {
            epubChapter.lastChapter = lastEpubChapter;
            lastEpubChapter.nextChapter = epubChapter;
        }
        [chapterArray addObject:epubChapter];
    }
    
    return [chapterArray copy];
    
}

//解析epub目录
- (EpubCatalog *)parseToCatalogWithNcxPath:(NSString *)ncxPath{
    //获取工程目录的ncx文件
    NSData *xmlData = [[NSData alloc] initWithContentsOfFile:ncxPath];
    
    //使用NSData对象初始化
    GDataXMLDocument *doc = [[GDataXMLDocument alloc] initWithData:xmlData  options:0 error:nil];
    
    //获取根节点
    GDataXMLElement *rootElement = [doc rootElement];
    
    //获取根节点下的节点
    NSArray *elements = rootElement.children;
    
    EpubCatalog *catalog = [[EpubCatalog alloc]init];
    
    for (GDataXMLElement *ele in elements) {
        if ([ele.name isEqualToString:@"docTitle"]) {
            catalog.bookName = ele.stringValue;
            continue;
        }
        if ([ele.name isEqualToString:@"docAuthor"]) {
            catalog.bookAuthor = ele.stringValue;
            continue;
        }
        if ([ele.name isEqualToString:@"navMap"]) {
            NSMutableArray *directory_trees = [NSMutableArray array];
            NSArray *navElements = ele.children;
            for (GDataXMLElement *navElement in navElements) {
                EpubChapter *chapter = [self parseToContentWithNavElement:navElement epubCatalog:catalog hierarchy:0];
                [directory_trees addObject:chapter];
            }
            catalog.directory_trees = directory_trees;
            
            continue;
        }
    }
    
    catalog.chapters = [self parseToOrderChaptersWithEpubCatalog:catalog];
    
    return catalog;
}

//解析epub章节顺序
- (NSArray<EpubChapter *> *)parseToOrderChaptersWithOpfPath:(NSString *)opfPath{
    
    NSArray *epubManifestArray = [self parseToManifestWithOpfPath:opfPath];
    NSMutableArray *chapterArray = [NSMutableArray array];
    GDataXMLElement *spine = [self xmlElementWithLocalName:@"spine" xmlPath:opfPath];
    NSArray *itemrefs = [spine elementsForLocalName:@"itemref" URI:spine.URI];
    NSInteger playOrder = 0;
    for (GDataXMLElement *itemref in itemrefs) {
        
        NSString *contentPathId = [[itemref attributeForName:@"idref"] stringValue];
        EpubChapter *epubChapter = nil;
        
        for (EpubChapter *epubManifest in epubManifestArray) {
            if ([contentPathId isEqualToString:epubManifest.contentPathId]) {
                epubChapter = epubManifest;
                epubChapter.playOrder = playOrder++;
                break;
            }
        }
        
        EpubChapter *lastEpubChapter = chapterArray.lastObject;
        if (lastEpubChapter) {
            epubChapter.lastChapter = lastEpubChapter;
            lastEpubChapter.nextChapter = epubChapter;
        }
        if (epubChapter) {
            [chapterArray addObject:epubChapter];
        }
    }
    
    return [chapterArray copy];
}

#endif


@end
