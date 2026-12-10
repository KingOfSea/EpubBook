
#import <UIKit/UIKit.h>
#import "EpubView.h"
#import "EpubDataBase.h"

extern NSString * const EpubMarkChoosed;

@interface EpubRenderViewController : UIViewController

@property (nonatomic, strong, readonly) EpubView *epubView;
@property (nonatomic, strong, readonly) EpubPage *epubPage;
/// 宽屏左右两页时右边那一页，窄屏为 nil
@property (nonatomic, strong, readonly) EpubPage *rightPage;
@property (nonatomic, strong, readonly) EpubBookModel *bookModel;

- (instancetype)initWithEpubPage:(EpubPage *)epubPage EpubBookModel:(EpubBookModel *)bookModel;

/// 宽屏左右两页：epubPage 画在左边，rightPage 画在右边
- (instancetype)initWithEpubPage:(EpubPage *)epubPage
                       rightPage:(EpubPage *)rightPage
                   EpubBookModel:(EpubBookModel *)bookModel;

@end
