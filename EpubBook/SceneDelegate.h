//
//  SceneDelegate.h
//  EpubBook
//
//  负责创建和持有窗口。iOS 27 SDK 起，App 必须采用 UIScene 生命周期，否则启动即崩溃。
//

#import <UIKit/UIKit.h>

@interface SceneDelegate : UIResponder <UIWindowSceneDelegate>

@property (strong, nonatomic) UIWindow *window;

@end
