//
//  EpubCSS.h
//  EpubBook
//
//  一个只覆盖电子书常用语法的 CSS 解析与层叠实现：
//    - 选择器：标签、.class、#id、后代（空格）、子元素（>），逗号分组
//    - 属性：font-size / font-weight / font-style / font-family / color /
//            text-align / line-height / text-indent / letter-spacing /
//            text-decoration / margin / display / width / height
//  不支持的语法（属性选择器、@media 等）直接跳过，不影响阅读。
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@class GDataXMLElement;

typedef NS_ENUM(NSInteger, EpubCSSDisplay) {
    EpubCSSDisplayInline = 0,
    EpubCSSDisplayBlock,
    EpubCSSDisplayNone,
};

/// 计算后的样式。数值属性用 0 / -1 表示"书上没写"，层叠时只覆盖写了的属性
@interface EpubCSSStyle : NSObject <NSCopying>

@property (nonatomic, assign) CGFloat fontSize;      // pt，0 表示未指定
@property (nonatomic, assign) BOOL fontSizeExplicit; // 字号是 CSS 里明确写的（标题默认加粗加大时用）
@property (nonatomic, assign) BOOL bold;
@property (nonatomic, assign) BOOL boldExplicit;
@property (nonatomic, assign) BOOL italic;
@property (nonatomic, assign) BOOL underline;
@property (nonatomic, assign) BOOL strikethrough;
@property (nonatomic, copy, nullable) NSString *fontFamily;   // nil 表示未指定
@property (nonatomic, strong, nullable) UIColor *color;       // nil 表示未指定
@property (nonatomic, assign) NSInteger textAlign;   // NSNotFound 表示未指定，否则是 NSTextAlignment
@property (nonatomic, assign) CGFloat lineHeight;    // pt，0 表示未指定
@property (nonatomic, assign) CGFloat textIndent;    // pt，-1 表示未指定
@property (nonatomic, assign) CGFloat marginTop;     // pt
@property (nonatomic, assign) CGFloat marginBottom;  // pt
@property (nonatomic, assign) CGFloat kern;          // pt，NAN 表示未指定
@property (nonatomic, assign) CGFloat width;         // 图片宽度，pt，0 表示未指定
@property (nonatomic, assign) CGFloat height;        // 图片高度，pt，0 表示未指定
@property (nonatomic, assign) CGFloat widthPercent;  // 0..1，-1 表示未指定
@property (nonatomic, assign) CGFloat heightPercent; // 0..1，-1 表示未指定
@property (nonatomic, assign) EpubCSSDisplay display;

@end

@interface EpubCSSStyleSheet : NSObject

- (instancetype)initWithCSSString:(nullable NSString *)css;

/// 按层叠规则计算 stack（从根元素到当前元素）最末元素的样式。
/// baseFontSize 是用户设置的正文字号，相当于 CSS 里的 1em（默认 16px）
- (EpubCSSStyle *)styleForElementStack:(NSArray<GDataXMLElement *> *)stack
                          baseFontSize:(CGFloat)baseFontSize;

/// 把一段样式声明（"font-size:2em;color:red"）应用到已有样式上，inline style 用
- (void)applyDeclarationString:(NSString *)declarations
                       toStyle:(EpubCSSStyle *)style
                     baseStyle:(nullable EpubCSSStyle *)base;

@end

NS_ASSUME_NONNULL_END
