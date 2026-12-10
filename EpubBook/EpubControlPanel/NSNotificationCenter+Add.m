

#import "NSNotificationCenter+Add.h"
#import <objc/runtime.h>

@implementation NSNotificationCenter (Add)

+ (void)postNotificationName:(NSString *)aName{
    [self postNotificationName:aName object:nil userInfo:nil];
}

+ (void)postNotificationName:(NSString *)aName object:(id)anObject{
    [self postNotificationName:aName object:anObject userInfo:nil];
}

+ (void)postNotificationName:(NSString *)aName userInfo:(NSDictionary *)aUserInfo{
    [self postNotificationName:aName object:nil userInfo:aUserInfo];
}

+ (void)postNotificationName:(NSString *)aName object:(id)anObject userInfo:(NSDictionary *)aUserInfo{
    [[self defaultCenter] postNotificationName:aName object:anObject userInfo:aUserInfo];
}

+ (id<NSObject>)addObserverForName:(NSString *)name usingBlock:(void (^)(NSNotification *))block{
    return [self addObserverForName:name object:nil queue:[NSOperationQueue mainQueue] usingBlock:block];
}

+ (id<NSObject>)addObserverForName:(NSString *)name queue:(NSOperationQueue *)queue usingBlock:(void (^)(NSNotification *))block{
    return [self addObserverForName:name object:nil queue:queue usingBlock:block];
}

+ (id<NSObject>)addObserverForName:(NSString *)name object:(id)obj queue:(NSOperationQueue *)queue usingBlock:(void (^)(NSNotification *))block{
    return [[self defaultCenter] addObserverForName:name object:obj queue:queue usingBlock:block];
}

+ (void)removeObserver:(id)observer name:(NSString *)aName{
    [self removeObserver:observer name:aName object:nil];
}

+ (void)removeObserver:(id)observer name:(NSString *)aName object:(id)anObject{
    [[self defaultCenter]removeObserver:observer name:aName object:anObject];
}


@end


/**
 保存观察者 token 的容器，作为关联对象挂在调用者身上；
 调用者释放时它随之释放，并在 dealloc 中移除所有观察者。
 */
@interface EpubNotificationTokenBag : NSObject
@property (nonatomic, strong) NSMutableArray<id<NSObject>> *tokens;
@end

@implementation EpubNotificationTokenBag

- (instancetype)init{
    self = [super init];
    if (self) {
        _tokens = [NSMutableArray array];
    }
    return self;
}

- (void)dealloc{
    for (id<NSObject> token in _tokens) {
        [[NSNotificationCenter defaultCenter] removeObserver:token];
    }
}

@end

static const void *EpubNotificationTokenBagKey = &EpubNotificationTokenBagKey;

@implementation NSObject (EpubNotificationObserving)

- (void)epub_addObserverForName:(NSString *)name usingBlock:(void (^)(NSNotification *))block{
    EpubNotificationTokenBag *bag = objc_getAssociatedObject(self, EpubNotificationTokenBagKey);
    if (!bag) {
        bag = [EpubNotificationTokenBag new];
        objc_setAssociatedObject(self, EpubNotificationTokenBagKey, bag, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    id<NSObject> token = [NSNotificationCenter addObserverForName:name usingBlock:block];
    [bag.tokens addObject:token];
}

@end
