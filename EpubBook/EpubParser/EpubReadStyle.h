#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
@interface EpubReadStyle : NSObject

@property (nonatomic, strong) UIFont *font;//显示字体大小
@property (nonatomic, strong) UIColor *textColor;//显示字体颜色
@property (nonatomic, strong) UIColor *linkColor;//链接颜色
@property (nonatomic, strong) UIColor *bottomLineColor;//下划线颜色
@property (nonatomic, assign) CGSize showSize;//显示区域大小（不含页边距）

@property (nonatomic, assign) NSInteger columnCount;//一屏排几页：窄屏 1 页，宽屏（iPhone Duo 展开、iPad、横屏）左右两页
@property (nonatomic, assign) CGFloat columnWidth;//单页（单栏）文字宽度
@property (nonatomic, assign) CGFloat columnGutter;//两页之间的间距，单页时为 0
@property (nonatomic, assign, readonly) CGSize layoutViewSize;//生成当前布局时阅读视图的尺寸
@property (nonatomic, assign, readonly) NSInteger layoutGeneration;//每次布局变化加一，用来失效分页缓存

+ (instancetype)sharedInstance;

/// 按阅读视图的尺寸更新排版区域和栏数。尺寸没变时什么也不做
- (void)updateLayoutWithViewSize:(CGSize)viewSize;

+ (BOOL)isSameFont:(UIFont *)font color:(UIColor *)color;

/// 书的 CSS 里写的文字颜色。夜间模式（正文字色偏亮）下，书里写的深色会压成正文颜色，
/// 否则就是黑底黑字。白天模式原样返回
+ (UIColor *)textColorForCSSColor:(nullable UIColor *)cssColor;
+ (NSDictionary *)attributesForTitle;
+ (NSDictionary *)attributesForContent;
+ (NSDictionary *)attributesForLink;

@end
