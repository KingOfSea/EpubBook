//
//  EpubPDFReaderViewController.h
//  EpubBook
//
//  PDF 阅读页，过渡方案：用系统 PDFKit 显示，左右翻页，记住读到第几页。
//  新引擎（reader-core，PDFium）接入后由它替换。
//

#import <UIKit/UIKit.h>
#import "EpubDataBase.h"

NS_ASSUME_NONNULL_BEGIN

@interface EpubPDFReaderViewController : UIViewController

/// 要打开的书，必须是 PDF。阅读进度存在 currentIndex（从 0 开始的页码）
@property (nonatomic, strong) EpubBookModel *bookModel;

@end

NS_ASSUME_NONNULL_END
