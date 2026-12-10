
#import <Foundation/Foundation.h>

@interface NSNotificationCenter (Add)

+ (void)postNotificationName:(NSString *)aName;
+ (void)postNotificationName:(NSString *)aName object:(id)anObject;
+ (void)postNotificationName:(NSString *)aName userInfo:(NSDictionary *)aUserInfo;
+ (void)postNotificationName:(NSString *)aName object:(id)anObject userInfo:(NSDictionary *)aUserInfo;

+ (id <NSObject>)addObserverForName:(NSString *)name usingBlock:(void (^)(NSNotification *note))block;
+ (id <NSObject>)addObserverForName:(NSString *)name queue:(NSOperationQueue *)queue usingBlock:(void (^)(NSNotification *note))block;
+ (id <NSObject>)addObserverForName:(NSString *)name object:(id)obj queue:(NSOperationQueue *)queue usingBlock:(void (^)(NSNotification *note))block;

+ (void)removeObserver:(id)observer name:(NSString *)aName;
+ (void)removeObserver:(id)observer name:(NSString *)aName object:(id)anObject;

@end

@interface NSObject (EpubNotificationObserving)

/**
 在主队列上监听通知，监听的生命周期与调用者绑定：调用者释放时自动移除观察者。
 block 内请使用 weakSelf，避免循环引用。
 */
- (void)epub_addObserverForName:(NSString *)name usingBlock:(void (^)(NSNotification *note))block;

@end
