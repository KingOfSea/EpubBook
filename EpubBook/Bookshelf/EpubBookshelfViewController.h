//
//  EpubBookshelfViewController.h
//  EpubBook
//
//  书架：封面网格。右上角「+」从文件导入或打开 Wi-Fi 传书；
//  其它 App 的「用 EpubBook 打开」由 SceneDelegate 转到 -importURLs:。
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface EpubBookshelfViewController : UIViewController

/// 外部 App、文件 App 送来的文件都从这里进书架
- (void)importURLs:(NSArray<NSURL *> *)urls;

@end

NS_ASSUME_NONNULL_END
