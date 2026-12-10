#import "EpubReadStyle.h"

@interface EpubReadStyle ()
@property (nonatomic, assign) CGSize layoutViewSize;
@property (nonatomic, assign) NSInteger layoutGeneration;
@end

@implementation EpubReadStyle

+ (instancetype)sharedInstance{
    static EpubReadStyle *sharedInstance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sharedInstance = [[super alloc]init];
    });
    return sharedInstance;
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        CGFloat width = [UIScreen mainScreen].bounds.size.width-32;
        CGFloat height = [UIScreen mainScreen].bounds.size.height-80;
        self.showSize = CGSizeMake(width, height);
        self.columnCount = 1;
        self.columnWidth = width;
        self.font = [UIFont systemFontOfSize:17];
        self.textColor = [UIColor blackColor];
        self.linkColor = [UIColor blueColor];
    }
    return self;
}

- (void)updateLayoutWithViewSize:(CGSize)viewSize{
    if (viewSize.width <= 0 || viewSize.height <= 0) return;
    if (CGSizeEqualToSize(viewSize, _layoutViewSize)) return;

    _layoutViewSize = viewSize;
    _layoutGeneration++;

    CGFloat width = viewSize.width - 32;
    CGFloat height = viewSize.height - 80;
    self.showSize = CGSizeMake(width, height);

    // 宽屏排两栏，像打开的书。按每栏最小宽度来判：一栏少于 300pt 太窄，
    // 416pt（=2×300+栏距）以上才拆两栏。
    // iPhone 竖屏 361pt、折叠屏外屏都还是 1 栏；
    // iPhone Duo 展开后 667pt、手机横屏 820pt、iPad 都是 2 栏。
    CGFloat minColumnWidth = 300;
    CGFloat gutter = 28;
    NSInteger columns = width >= minColumnWidth * 2 + gutter ? 2 : 1;
    self.columnCount = columns;
    self.columnGutter = columns == 2 ? gutter : 0;
    self.columnWidth = columns == 2 ? (width - gutter) / 2.0 : width;
}

+ (BOOL)isSameFont:(UIFont *)font color:(UIColor *)color{

    //比较内容而不是指针：同样的字号或颜色可能是不同的对象
    BOOL isSameFont = [font isEqual:[EpubReadStyle sharedInstance].font];
    BOOL isSameColor = [color isEqual:[EpubReadStyle sharedInstance].textColor];
    return isSameFont&&isSameColor;
}

/// 亮度 0..1，用来判断一个颜色在深色背景上还看不看得清
static CGFloat EpubColorBrightness(UIColor *color){
    CGFloat r = 0, g = 0, b = 0, a = 1;
    if (![color getRed:&r green:&g blue:&b alpha:&a]) {
        CGFloat white = 0;
        if ([color getWhite:&white alpha:&a]) {
            r = g = b = white;
        }
    }
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

+ (UIColor *)textColorForCSSColor:(UIColor *)cssColor{
    UIColor *textColor = [EpubReadStyle sharedInstance].textColor;
    if (cssColor == nil) return textColor;
    // 白天模式的正文色本身是深的，书里的颜色照用
    BOOL lightText = EpubColorBrightness(textColor) > 0.5;
    if (!lightText || EpubColorBrightness(cssColor) >= 0.45) return cssColor;

    // 夜间模式下书里写的是深色：
    // 黑、深灰（正文、引文常见 #000 ~ #555）直接换成正文色；
    // 深红、深蓝这类有颜色的保留色相，提亮到深色背景上看得清
    CGFloat h = 0, s = 0, b = 0, a = 1;
    if (![cssColor getHue:&h saturation:&s brightness:&b alpha:&a] || s < 0.25) {
        return textColor;
    }
    return [UIColor colorWithHue:h saturation:MIN(s, 0.55) brightness:0.85 alpha:a];
}

+ (NSDictionary *)attributesForTitle{
    NSMutableParagraphStyle *paragraphStyle = [[NSMutableParagraphStyle alloc] init];

    paragraphStyle.alignment = NSTextAlignmentCenter;
    paragraphStyle.paragraphSpacing = 6;
    [paragraphStyle setLineSpacing:5];

    //    paragraphStyle.firstLineHeadIndent = readStyle.font.pointSize*2+3;
    return @{
             NSForegroundColorAttributeName:[EpubReadStyle sharedInstance].textColor,
             NSFontAttributeName:[UIFont boldSystemFontOfSize:[EpubReadStyle sharedInstance].font.pointSize+4],
             NSKernAttributeName:@(1.5),
             NSParagraphStyleAttributeName:paragraphStyle
             };
}

+ (NSDictionary *)attributesForContent{
    NSMutableParagraphStyle *paragraphStyle = [[NSMutableParagraphStyle alloc] init];
    paragraphStyle.paragraphSpacing = 5;
    [paragraphStyle setLineSpacing:4];
    paragraphStyle.firstLineHeadIndent = [EpubReadStyle sharedInstance].font.pointSize*2+3;
    paragraphStyle.alignment = NSTextAlignmentJustified;
    return @{
             NSForegroundColorAttributeName:[EpubReadStyle sharedInstance].textColor,
             NSFontAttributeName:[EpubReadStyle sharedInstance].font,
             NSKernAttributeName:@(1.5),
             NSParagraphStyleAttributeName:paragraphStyle
             };
}

+ (NSDictionary *)attributesForLink{
    NSMutableParagraphStyle *paragraphStyle = [[NSMutableParagraphStyle alloc] init];
    paragraphStyle.paragraphSpacing = 5;
    [paragraphStyle setLineSpacing:4];
    paragraphStyle.firstLineHeadIndent = [EpubReadStyle sharedInstance].font.pointSize*2+3;
    paragraphStyle.alignment = NSTextAlignmentJustified;
    return @{
             NSForegroundColorAttributeName:[EpubReadStyle sharedInstance].linkColor,
             NSFontAttributeName:[EpubReadStyle sharedInstance].font,
             NSKernAttributeName:@(1.5),
             NSParagraphStyleAttributeName:paragraphStyle,
             NSUnderlineStyleAttributeName:@(NSUnderlineStyleSingle)
             };
}

@end
