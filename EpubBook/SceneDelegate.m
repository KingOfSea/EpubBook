//
//  SceneDelegate.m
//  EpubBook
//

#import "SceneDelegate.h"
#import "EpubBookshelfViewController.h"

@interface SceneDelegate ()
@property (nonatomic, strong) EpubBookshelfViewController *bookshelf;
@end

@implementation SceneDelegate

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions{
    if (![scene isKindOfClass:[UIWindowScene class]]) {
        return;
    }
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.bookshelf = [EpubBookshelfViewController new];
    UINavigationController *naviVC = [[UINavigationController alloc] initWithRootViewController:self.bookshelf];
    self.window.rootViewController = naviVC;
    [self.window makeKeyAndVisible];

    // App 没在运行时，从其它 App「用 EpubBook 打开」：文件随启动参数一起送来
    [self importURLContexts:connectionOptions.URLContexts];
}

// App 已经在运行时，从其它 App 或「文件」里打开书
- (void)scene:(UIScene *)scene openURLContexts:(NSSet<UIOpenURLContext *> *)URLContexts {
    [self importURLContexts:URLContexts];
}

- (void)importURLContexts:(NSSet<UIOpenURLContext *> *)contexts {
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    for (UIOpenURLContext *context in contexts) {
        if (context.URL.isFileURL) {
            [urls addObject:context.URL];
        }
    }
    [self.bookshelf importURLs:urls];
}

@end
