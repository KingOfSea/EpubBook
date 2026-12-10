
#import <UIKit/UIKit.h>
#import "EpubBadgeModel.h"
#import "EpubParser.h"
@interface EpubView : UIView

@property (nonatomic, strong) EpubPage *epubPage;
/// 宽屏时右边那一页；窄屏时为 nil。坐标系和 epubPage 一样，绘制时整体右移一栏
@property (nonatomic, strong) EpubPage *rightPage;
/// 当前手势落在哪一页上（左页或右页），长按选词时用
@property (nonatomic, strong, readonly) EpubPage *activePage;

/// 屏幕上是否按左右两页排（和当前布局一致）
- (BOOL)isSpreadLayout;

/**
 根据返回的index，判断EpubView是否可以响应单击
 */
@property (nonatomic, copy) BOOL (^singleClick)(NSInteger index, EpubView *epubView);

/**
 长按事件

 @param doing 未松开时的处理事件
 @param done 松开后的处理事件
 */
- (void)longPressDoing:(void(^)(CFRange range, EpubView *epubView))doing
                  done:(void(^)(CFRange range, EpubView *epubView))done;

/**
 底部下划线

 @param range 需要划线的区域
 */
- (void)drawBottomLineWithRange:(CFRange)range;

- (void)drawAllLinesWithSelectRanges:(NSArray *)selectRanges badges:(NSArray *)badges;

@end
