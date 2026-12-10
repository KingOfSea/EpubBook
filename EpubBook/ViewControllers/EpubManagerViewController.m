
#import "EpubManagerViewController.h"
#import "EpubRenderViewController.h"
#import "HGDrawerViewController.h"
#import "EpubMindViewController.h"
#import "EpubMindListViewController.h"

#import "EpubMindView.h"
#import "EpubView.h"
#import "EpubControlNavigationBar.h"
#import "EpubControlPanel.h"
#import "EpubControlProgressBar.h"
#import "EpubControlFontBar.h"
#import "EpubControlNightModeBar.h"
#import "EpubControlMoreBar.h"

#import "EpubDataBase.h"
#import "EpubDefaultUtil.h"
#import "EpubViewModel.h"
#import "EpubNotificationHeader.h"
#import "CTFunction.h"

//#import "ShareSDKHandle.h"

@interface EpubManagerViewController ()<UIPageViewControllerDelegate,UIPageViewControllerDataSource>
{
    EpubBookModel *_bookModel;
    EpubParser *_epubParser;
}
@property (nonatomic, strong) UIPageViewController *pageViewController;
@property (nonatomic, strong) UIView *maskView;
@property (nonatomic, strong) EpubMindView *mindView;
@property (nonatomic, strong) EpubControlNavigationBar *controlNavigationBar;
@property (nonatomic, strong) EpubControlPanel *controlPanel;
@property (nonatomic, strong) EpubControlProgressBar *controlProgressView;
@property (nonatomic, strong) EpubControlNightModeBar *controlNightModeBar;
@property (nonatomic, strong) EpubControlFontBar *controlFontBar;
@property (nonatomic, strong) EpubControlMoreBar *controlMoreBar;

@property (nonatomic, strong) NSMutableArray *mindList;//从网络服务器端获取的想法列表
@property (nonatomic, assign) BOOL isMindsDownloaded;//记录当前章节是否已经下载过想法
@property (nonatomic, assign) BOOL isPageTurning;//是否正在翻页
@property (nonatomic, strong) NSString *chapterIdOfMindList;//想法列表的chapterId
@property (nonatomic, strong) EpubChapter *curChapter;//当前的epubChapter
@property (nonatomic, strong) EpubMarkModel *markModel;//选中的markModel
@property (nonatomic, assign) BOOL isPageAnimating;//避免点击过快时，动画压栈不成功产生的警告
@property (nonatomic, assign) BOOL isControlPanelShowing;//控制面板是否已经显示
@property (nonatomic, assign) BOOL isControlMoreBarShowing;//是否已经显示更多
@property (nonatomic, assign) BOOL isStatusBarShowing;//状态栏是否显示：控制面板出现前先显示，安全区才会算上状态栏
@property (nonatomic, strong) NSMutableSet<UIView *> *shownControlItems;//当前显示着的控制栏。重排时按它决定位置，不靠 frame 猜


@end


@implementation EpubManagerViewController

- (instancetype)initWithBookModel:(EpubBookModel *)bookModel epubParser:(EpubParser *)epubParser{
    self = [super init];
    if (self) {
        [self resetReadStyle];
        _bookModel = bookModel;
        _epubParser = epubParser;
        _mindList = [NSMutableArray array];
        _shownControlItems = [NSMutableSet set];
    }
    return self;
}

- (EpubBookModel *)bookModel{
    return _bookModel;
}

- (EpubParser *)epubParser{
    return _epubParser;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor whiteColor];
    // Do any additional setup after loading the view, typically from a nib.

    // 先按当前屏幕定好排版区域和栏数（iPhone Duo 展开等宽屏排两栏），再分页
    [[EpubReadStyle sharedInstance] updateLayoutWithViewSize:self.view.bounds.size];

    [self addPageViewController:nil];
    [self addControlPanels];
    [self addNotis];
    [self parseProgress];
    
}

- (void)addControlPanels{
    [self addMindView:nil];
    [self addControlProgressView:nil];
    [self addControlNightModeBar:nil];
    [self addControlFontBar:nil];
    //控制面板
//    [self addControlMoreBar:nil];
    [self addControlNavigationBar:nil];
    [self addControlPanel];
}

- (void)addPageViewController:(NSSet *)objects{
    _pageViewController = [[UIPageViewController alloc]init];
    _pageViewController.delegate = self;
    _pageViewController.dataSource = self;
    [self addChildViewController:_pageViewController];
    _pageViewController.view.frame = self.view.bounds;
    _pageViewController.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:_pageViewController.view];
    [self reloadPageViewController];
}

// 状态栏出现/消失、折叠屏展开、旋转都会改安全区，控制栏跟着重排
- (void)viewSafeAreaInsetsDidChange{
    [super viewSafeAreaInsetsDidChange];
    CGSize size = self.view.bounds.size;
    [self layoutControlItemsFromSize:size toSize:size];
}

- (void)viewDidLayoutSubviews{
    [super viewDidLayoutSubviews];
    CGSize size = self.view.bounds.size;
    EpubReadStyle *readStyle = [EpubReadStyle sharedInstance];
    if (size.width <= 0 || size.height <= 0) return;
    if (CGSizeEqualToSize(size, readStyle.layoutViewSize)) return;

    CGSize oldSize = readStyle.layoutViewSize;
    [readStyle updateLayoutWithViewSize:size];
    // 顶栏、底栏跟着窗口宽度走，展开/折叠、旋转后都要重排
    [self layoutControlItemsFromSize:oldSize toSize:size];
    // 旋转、展开/折叠后重新分页，回到当前阅读位置
    if (_pageViewController && _epubParser.epubCatalog.chapters.count > 0) {
        [self reloadPageViewController];
    }
}

#pragma mark - 控制栏与安全区

/// 控制栏内容区（不含安全区）的高度
- (CGFloat)contentHeightOfControlItem:(UIView *)item{
    if (item == _controlNavigationBar) return 44;
    if (item == _controlPanel) return 50;
    return 60;
}

/// 顶栏：内容 44pt，上面让出状态栏（Duo 折叠时状态栏和圆环在顶上）；
/// 状态栏还没出来时至少按 20pt 留，和原来的 64pt 一致
- (CGFloat)navigationBarHeight{
    return [self contentHeightOfControlItem:_controlNavigationBar] + MAX(self.view.safeAreaInsets.top, 20);
}

/// 按安全区更新控制栏的高度和内边距：背景铺满到屏幕边缘，按钮让开安全区
/// （Duo 展开时右侧是状态栏圆环那一列，底部是横条）
- (void)applySafeAreaToControlItem:(UIView *)item{
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGRect frame = item.frame;
    frame.size.width = self.view.bounds.size.width;
    if (item == _controlNavigationBar) {
        frame.size.height = [self navigationBarHeight];
        item.layoutMargins = UIEdgeInsetsMake(frame.size.height - [self contentHeightOfControlItem:item], safe.left, 0, safe.right);
    } else {
        frame.size.height = [self contentHeightOfControlItem:item] + safe.bottom;
        item.layoutMargins = UIEdgeInsetsMake(0, safe.left, safe.bottom, safe.right);
    }
    item.frame = frame;
}

- (void)markControlItem:(UIView *)item shown:(BOOL)shown{
    if (!item) return;
    if (shown) {
        [_shownControlItems addObject:item];
    } else {
        [_shownControlItems removeObject:item];
    }
}

/// 顶导、底导和各控制条按当前窗口尺寸和安全区重排，不改变显示/隐藏状态
- (void)layoutControlItemsFromSize:(CGSize)oldSize toSize:(CGSize)newSize{
    if (newSize.width <= 0 || newSize.height <= 0) return;

    if (_controlNavigationBar) {
        BOOL shown = [_shownControlItems containsObject:_controlNavigationBar];
        [self applySafeAreaToControlItem:_controlNavigationBar];
        CGRect frame = _controlNavigationBar.frame;
        frame.origin.y = shown ? 0 : -frame.size.height;
        _controlNavigationBar.frame = frame;
    }
    for (UIView *item in @[_controlPanel, _controlProgressView, _controlNightModeBar, _controlFontBar]) {
        if (!item) continue;
        BOOL shown = [_shownControlItems containsObject:item];
        [self applySafeAreaToControlItem:item];
        CGRect frame = item.frame;
        frame.origin.y = shown ? newSize.height - frame.size.height : newSize.height;
        item.frame = frame;
    }
    if (_controlMoreBar) {
        CGRect frame = _controlMoreBar.frame;
        frame.origin.x = newSize.width - frame.size.width;
        _controlMoreBar.frame = frame;
    }
    if (_mindView) {
        _mindView.center = CGPointMake(newSize.width / 2.0, newSize.height / 2.0);
    }
}

- (void)reloadPageViewController{
    EpubPage *epubPage = nil;
    NSArray *chapters = _epubParser.epubCatalog.chapters;
    _curChapter = _bookModel.currentChapter?chapters[_bookModel.currentChapter]:chapters.firstObject;
    EpubContent *epubContent = [_curChapter epubContent];
    NSArray *pageArray = epubContent.pages;
    EpubPage *pageModel = pageArray[0];
    for (EpubPage *page in pageArray) {
        if (page.range.location+page.range.length>_bookModel.currentIndex) {
            pageModel = page;
            break;
        }
    }
    epubPage = pageModel;

    EpubRenderViewController *vc = [self renderViewControllerWithPage:epubPage];
    __weak typeof(self) weakSelf = self;
    _isPageTurning = YES;
    [_pageViewController setViewControllers:@[vc]
                                  direction:UIPageViewControllerNavigationDirectionForward
                                   animated:NO
                                 completion:^(BOOL f){
                                     [weakSelf pageViewControllerHasFinishedAnimate:vc];
                                     weakSelf.isPageTurning = NO;
                                 }];
}

#pragma mark - 左右两页

/// 下一章的第一页（跳过没有内容的章节），没有下一章时返回 nil
- (EpubPage *)firstPageAfterContent:(EpubContent *)content{
    EpubChapter *chapter = content.epubChapter.nextChapter;
    while (chapter) {
        NSArray *pageArray = chapter.epubContent.pages;
        if (pageArray.count) {
            return pageArray.firstObject;
        }
        chapter = chapter.nextChapter;
    }
    return nil;
}

/// 上一章的最后一页（跳过没有内容的章节），没有上一章时返回 nil
- (EpubPage *)lastPageBeforeContent:(EpubContent *)content{
    EpubChapter *chapter = content.epubChapter.lastChapter;
    while (chapter) {
        NSArray *pageArray = chapter.epubContent.pages;
        if (pageArray.count) {
            return pageArray.lastObject;
        }
        chapter = chapter.lastChapter;
    }
    return nil;
}

/// 宽屏时一屏放两页：page 当左页，右页接它的下一页；章末接下一章的第一页
- (NSArray<EpubPage *> *)spreadWithPage:(EpubPage *)page{
    if (page == nil) {
        return @[];
    }
    if ([EpubReadStyle sharedInstance].columnCount <= 1) {
        return @[page];
    }
    if (page.nextPage) {
        return @[page, page.nextPage];
    }
    EpubPage *nextChapterPage = [self firstPageAfterContent:page.epubContent];
    if (nextChapterPage) {
        // 下一章的第一页已经在这一屏的右页显示过，后面从第二页开始两页一对
        nextChapterPage.epubContent.pairingOffset = 1;
        return @[page, nextChapterPage];
    }
    return @[page];
}

/// 让 page 所在的那一对页面当左页：宽屏下从章节第一页起两页一对
- (EpubPage *)spreadLeftPageForPage:(EpubPage *)page{
    if (page == nil) {
        return nil;
    }
    if ([EpubReadStyle sharedInstance].columnCount <= 1) {
        return page;
    }
    NSArray<EpubPage *> *pages = page.epubContent.pages;
    if (pages.count == 0) {
        return page;
    }
    NSInteger offset = page.epubContent.pairingOffset > 0 ? 1 : 0;
    NSInteger index = MIN(MAX(page.currentPage, 0), (NSInteger)pages.count - 1);
    NSInteger start = index - ((index - offset + 2) % 2);
    if (start < offset) {
        // 本章第一页是上一章结尾那一屏的右页，左页要回到上一章的最后一页
        EpubPage *lastPage = [self lastPageBeforeContent:page.epubContent];
        return lastPage ?: page;
    }
    return pages[start];
}

/// 一屏显示的最后一页：宽屏时是右页
- (EpubPage *)lastPageOfViewController:(EpubRenderViewController *)viewController{
    return viewController.rightPage ?: viewController.epubPage;
}

- (EpubRenderViewController *)renderViewControllerWithPage:(EpubPage *)page{
    EpubPage *leftPage = [self spreadLeftPageForPage:page];
    NSArray<EpubPage *> *spread = [self spreadWithPage:leftPage];
    EpubPage *rightPage = spread.count > 1 ? spread[1] : nil;
    return [[EpubRenderViewController alloc]initWithEpubPage:leftPage rightPage:rightPage EpubBookModel:_bookModel];
}

#if 1
- (void)addMindView:(NSSet *)objects{
    _mindView = [EpubMindView mindView];
    _mindView.center = self.view.center;
    _mindView.hidden = YES;
    [self.view addSubview:_mindView];
    __weak typeof(self) weakSelf = self;
    [_mindView setActionHandle:^(EpubMindViewAction action) {
        [weakSelf mindViewDidSelected:action];
    }];
}

- (void)hideMindView:(BOOL)hide{
    [self.view bringSubviewToFront:_mindView];
    _mindView.hidden = hide;
}

- (void)resetReadStyle{
    EpubReadStyle *readStyle = [EpubReadStyle sharedInstance];
    UIFont *font = [EpubDefaultUtil readFont];
    if (!font) {
        font = font?:[UIFont systemFontOfSize:14];
        [EpubDefaultUtil setReadFont:font];
    }
    readStyle.font = font;
    readStyle.bottomLineColor = [EpubMindView mindView].lineColor;
    readStyle.textColor = [EpubDefaultUtil isNightMode]?EpubReadNightTextColor:EpubReadDayTextColor;
    readStyle.linkColor = [EpubDefaultUtil isNightMode]?EpubReadNightLinkColor:EpubReadDayLinkColor;
}

- (void)addNotis{
    __weak typeof(self) weakSelf = self;
    __weak EpubReadStyle *weakReadStyle = [EpubReadStyle sharedInstance];
    [self epub_addObserverForName:Epub_FontChanged usingBlock:^(NSNotification *note) {
        [weakSelf reloadPageViewController];
    }];
    [self epub_addObserverForName:EpubLinkInfoClickedNotification usingBlock:^(NSNotification *note) {
        EpubLinkInfo *linkInfo = note.object;
        EpubChapter *epubChapter = [EpubViewModel getChapterWithLinkInfo:linkInfo epubCatalog:weakSelf.epubParser.epubCatalog];
        [weakSelf resetWithChapter:epubChapter];
    }];
    [self epub_addObserverForName:Epub_NightModeChanged usingBlock:^(NSNotification *note) {
        if ([EpubDefaultUtil isNightMode]) {
            weakReadStyle.textColor = EpubReadNightTextColor;
            weakReadStyle.linkColor = EpubReadNightLinkColor;
            [weakSelf reloadPageViewController];
            weakSelf.controlPanel.backgroundColor = EpubReadNightViewColor;
            weakSelf.controlNavigationBar.backgroundColor = EpubReadNightNavColor;
            weakSelf.controlMoreBar.backgroundColor = EpubReadNightNavColor;
            return;
        }
        weakReadStyle.textColor = EpubReadDayTextColor;
        weakReadStyle.linkColor = EpubReadDayLinkColor;
        [weakSelf reloadPageViewController];
        weakSelf.controlPanel.backgroundColor = [UIColor whiteColor];
        weakSelf.controlNavigationBar.backgroundColor = EpubReadDayNavColor;
        weakSelf.controlMoreBar.backgroundColor = EpubReadDayNavColor;
        return;
    }];
    [self epub_addObserverForName:EpubMarkChoosed usingBlock:^(NSNotification *note) {
        weakSelf.markModel = note.object;
        [weakSelf hideMindView:!weakSelf.mindView.hidden];
    }];
    [self epub_addObserverForName:EpubDataBaseMarkTableDelete usingBlock:^(NSNotification *note) {
        NSDictionary *userInfo = note.userInfo;
        EpubMarkModel *markModel = userInfo[@"MarkModel"];
        NSMutableArray *temp_MindList = [NSMutableArray arrayWithArray:weakSelf.mindList];
        for (EpubMarkModel *model in weakSelf.mindList) {
            if (markModel == model) {
                [temp_MindList removeObject:model];
            }
        }
        [weakSelf.mindList removeAllObjects];
        [weakSelf.mindList addObjectsFromArray:temp_MindList];
    }];
    [self epub_addObserverForName:EpubBadgeButtonClickedNotification usingBlock:^(NSNotification *note) {
        NSArray *arr = note.object;
        NSLog(@"%@",note.object);
        EpubMindListViewController *vc = [EpubMindListViewController new];
        vc.mindList = arr;
        [weakSelf.fatherController.navigationController pushViewController:vc animated:YES];
    }];
}

- (void)addControlNavigationBar:(NSSet *)objects{
    _controlNavigationBar = [[EpubControlNavigationBar alloc]initWithFrame:CGRectMake(0, -64, self.view.frame.size.width, 64)];
    __weak typeof(self) weakSelf = self;
    [_controlNavigationBar setBackHandle:^{
        [weakSelf.fatherController.navigationController popViewControllerAnimated:YES];
    }];
    [_controlNavigationBar setMoreHandle:^{
        if (weakSelf.isControlMoreBarShowing) {
            [weakSelf hideControlMoreBar:YES animate:YES];
        }else{
            [weakSelf hideControlMoreBar:NO animate:YES];
        }
    }];
    [self.view addSubview:_controlNavigationBar];
}

//- (void)addControlMoreBar:(NSSet *)objects{
//    _controlMoreBar = [[EpubControlMoreBar alloc]initWithFrame:CGRectMake(self.view.frame.size.width-105, -135, 105, 135)];
//    __weak typeof(self) weakSelf = self;
//    [_controlMoreBar setShareHandle:^{
//        
//        NSString *bookName = weakSelf.model.articleName;
//        NSString *articleId = weakSelf.model.articleId;
//        NSString *type = @"1"; //book
//        NSString *imageStr = weakSelf.model.coverUrl;
//        [BKShareHandle shareContent:bookName shareType:type contentId:articleId imageStr:imageStr];
//    }];
//    [_controlMoreBar setTipoffHandle:^{
//        BKTipoffsViewController *tipoffsViewController = [[BKTipoffsViewController alloc]init];
//        tipoffsViewController.model = weakSelf.model;
//        [weakSelf.fatherController.navigationController pushViewController:tipoffsViewController animated:YES];
//    }];
//    [_controlMoreBar setMarkHandle:^{
//        [weakSelf addBookMark];
//    }];
//    [self.view addSubview:_controlMoreBar];
//}

- (void)addControlPanel{
    _controlPanel = [[EpubControlPanel alloc]initWithFrame:CGRectMake(0, self.view.frame.size.height, self.view.frame.size.width, 50)];
    __weak typeof(self) weakSelf = self;
    [_controlPanel setPanelClick:^(EpubControlPanelType type) {
        [weakSelf panelClickWithType:type];
    }];
    [self.view addSubview:_controlPanel];
}

- (void)addControlProgressView:(NSSet *)objects{
    _controlProgressView = [[EpubControlProgressBar alloc]initWithFrame:CGRectMake(0, self.view.frame.size.height, self.view.frame.size.width, 60)];
    __weak typeof(self) weakSelf = self;
    [_controlProgressView setChooseChapter:^(EpunControlProgressBtnType type) {
        EpubRenderViewController *vc = weakSelf.pageViewController.viewControllers.firstObject;
        EpubChapter *chapter = vc.epubPage.epubContent.epubChapter;
        chapter = (type == EpunControlProgressBtnTypeLast)?chapter.lastChapter:chapter.nextChapter;
        [weakSelf resetWithChapter:chapter];
    }];
    [_controlProgressView setChooseProgress:^(CGFloat progress) {
        [weakSelf resetWithProgress:progress];
    }];
    [self.view addSubview:_controlProgressView];
}

- (void)addControlFontBar:(NSSet *)objects{
    _controlFontBar = [[EpubControlFontBar alloc]initWithFrame:CGRectMake(0, self.view.frame.size.height, self.view.frame.size.width, 60)];
    [self.view addSubview:_controlFontBar];
}

- (void)addControlNightModeBar:(NSSet *)objects{
    _controlNightModeBar = [[EpubControlNightModeBar alloc]initWithFrame:CGRectMake(0, self.view.frame.size.height, self.view.frame.size.width, 60)];
    [self.view addSubview:_controlNightModeBar];
}

- (void)parseProgress{
    
    [_epubParser parseProgressCompletion:^(NSInteger totalLength) {
        EpubRenderViewController *curViewController = _pageViewController.childViewControllers.firstObject;
        EpubPage *pageModel = curViewController.epubPage;
        [self reloadProgressWithEpubPage:pageModel];
    }];
}

- (void)reloadProgressWithEpubPage:(EpubPage *)epubPage{
    if (_epubParser.epubCatalog.totalLength == 0) {
        return;
    }

    EpubChapter *epubChapter = epubPage.epubContent.epubChapter;
    NSInteger offset = NSRangeGetEndLocation(epubPage.range)+epubChapter.rangeInTotal.location;
    NSInteger total = epubChapter.epubCatalog.totalLength;
    
    CGFloat progress = offset/(total*1.0);
    _controlProgressView.progress = progress;
}


#pragma mark - 根据进度跳转对应章节
- (void)resetWithProgress:(CGFloat)progress{
    NSInteger location = progress*(_epubParser.epubCatalog.totalLength-1);
    location = location>=0?location:0;
    NSInteger index = 0;
    EpubContent *epubContent = nil;
    EpubPage *newPageModel = nil;
    
    for (; index<_epubParser.epubCatalog.chapters.count; index++) {
        EpubChapter *epubChapter = _epubParser.epubCatalog.chapters[index];
        if (NSRangeContainsLocation(epubChapter.rangeInTotal, location)) {
            epubContent = epubChapter.epubContent;
            
            NSInteger locationInChapter = location-epubChapter.rangeInTotal.location;
            NSArray *pages = epubContent.pages;
            for (EpubPage *pageModel in pages) {
                if (NSRangeContainsLocation(pageModel.range, locationInChapter)) {
                    newPageModel = pageModel;
                    break;
                }
            }
            
            break;
        }
    }
    if (![self isBookHasBuyedWithChapter:newPageModel.epubContent.epubChapter]) {
        return;
    }
    EpubRenderViewController *vc = [self renderViewControllerWithPage:newPageModel];
    
    __weak typeof(self) weakSelf = self;
    _isPageTurning = YES;
    [_pageViewController setViewControllers:@[vc]
                                  direction:UIPageViewControllerNavigationDirectionForward
                                   animated:NO
                                 completion:^(BOOL finished){
                                     if (finished) {
                                         [weakSelf pageViewControllerHasFinishedAnimate:vc];
                                     }
                                 }];
    
}

#pragma mark - 根据书签或者想法跳转对应章节
- (void)resetWithMarkModel:(EpubMarkModel *)markModel{
    EpubRenderViewController *curVC = _pageViewController.viewControllers.firstObject;
    EpubChapter *epubChapter = _epubParser.epubCatalog.chapters[markModel.playOrder];
    EpubContent *epubContent = epubChapter.epubContent;
    NSArray *pageArray = epubContent.pages;
    EpubPage *pageModel = pageArray.firstObject;
    for (EpubPage *page in pageArray) {
        if (page.range.location+page.range.length>markModel.indexStart) {
            pageModel = page;
            break;
        }
    }
    EpubRenderViewController *vc = [self renderViewControllerWithPage:pageModel];

    UIPageViewControllerNavigationDirection direction;
    if (curVC.epubPage.epubContent.epubChapter.playOrder<markModel.playOrder) {
        direction = UIPageViewControllerNavigationDirectionForward;
    }else{
        direction = UIPageViewControllerNavigationDirectionReverse;
    }
    __weak typeof(self) weakSelf = self;
    _isPageTurning = YES;
    [self.pageViewController setViewControllers:@[vc] direction:direction animated:YES completion:^(BOOL finished) {
        
        if (finished) {
            [weakSelf pageViewControllerHasFinishedAnimate:vc];
        }
    }];
}
#pragma mark - 根据章节跳转
- (void)resetWithChapter:(EpubChapter *)chapter{
    if (!chapter) {
        return;
    }
    if (![self isBookHasBuyedWithChapter:chapter]) {
        return;
    }
    EpubRenderViewController *curVC = _pageViewController.viewControllers.firstObject;
    EpubContent *epubContent = chapter.epubContent;
    NSArray *pageArray = epubContent.pages;
    EpubRenderViewController *vc = [self renderViewControllerWithPage:pageArray.firstObject];
    UIPageViewControllerNavigationDirection direction;
    if (curVC.epubPage.epubContent.epubChapter.playOrder<chapter.playOrder) {
        direction = UIPageViewControllerNavigationDirectionForward;
    }else{
        direction = UIPageViewControllerNavigationDirectionReverse;
    }
    __weak typeof(self) weakSelf = self;
    _isPageTurning = YES;
    [self.pageViewController setViewControllers:@[vc] direction:direction animated:YES completion:^(BOOL finished) {
//        if (finished) {
        [weakSelf pageViewControllerHasFinishedAnimate:vc];
//        }
        
    }];
    
}

#endif

#pragma mark - UIPageViewControllerDataSource
- (UIViewController *)pageViewController:(UIPageViewController *)pageViewController viewControllerAfterViewController:(UIViewController *)viewController{
    
    if (_isPageAnimating) {
        return nil;
    }
    
    EpubRenderViewController *curViewController = (EpubRenderViewController *)viewController;

    // 一屏显示两页时，要按这一屏的最后一页往后翻；章末接下一章的第一页
    EpubPage *endPage = [self lastPageOfViewController:curViewController];
    EpubPage *nextPage = endPage.nextPage ?: [self firstPageAfterContent:endPage.epubContent];
    if (nextPage == nil) {//若没有下一章节
        if (_pageDidTurnEndOfBook) {
            _pageDidTurnEndOfBook(pageViewController, UIPageViewControllerNavigationDirectionReverse);
        }
        return nil;
    }
    return [self renderViewControllerWithPage:nextPage];
}

- (UIViewController *)pageViewController:(UIPageViewController *)pageViewController viewControllerBeforeViewController:(UIViewController *)viewController{
    
    if (_isPageAnimating) {
        return nil;
    }
    
    EpubRenderViewController *curViewController = (EpubRenderViewController *)viewController;
    // 一屏两页时，按左页往回翻；章首要退到上一章的最后一页
    EpubPage *prevPage = curViewController.epubPage.lastPage ?: [self lastPageBeforeContent:curViewController.epubPage.epubContent];
    if (prevPage == nil) {//若已经是第一页
        if (_pageDidTurnEndOfBook) {
            _pageDidTurnEndOfBook(pageViewController, UIPageViewControllerNavigationDirectionForward);
        }
        return nil;
    }
    return [self renderViewControllerWithPage:prevPage];
}

- (void)pageViewController:(UIPageViewController *)pageViewController didFinishAnimating:(BOOL)finished previousViewControllers:(NSArray<UIViewController *> *)previousViewControllers transitionCompleted:(BOOL)completed{
    EpubRenderViewController *curViewController = pageViewController.childViewControllers.firstObject;
    EpubRenderViewController *preViewController = (EpubRenderViewController *)previousViewControllers.firstObject;
    if (!completed) {//若翻页未完成，修改
        curViewController = preViewController;
    }
    if (finished) {
        _isPageAnimating = NO;
        self.view.userInteractionEnabled = YES;
        [self pageViewControllerHasFinishedAnimate:curViewController];
    }
    if (_pageDidTurnFinish) {
        _pageDidTurnFinish(pageViewController, completed, finished);
    }
}

- (void)pageViewControllerHasFinishedAnimate:(EpubRenderViewController *)renderViewController{
    // 进度按这一屏显示的最后一页（宽屏是右页）算，读得最远的位置才对
    EpubPage *endPage = [self lastPageOfViewController:renderViewController];
    [self reloadProgressWithEpubPage:endPage];
    _curChapter = endPage.epubContent.epubChapter;

    _bookModel.currentIndex = endPage.range.location;
    _bookModel.currentChapter = endPage.epubContent.epubChapter.playOrder;
    [EpubDataBase updateBookWithBookModel:_bookModel];
    _isPageTurning = YES;
}

- (void)pageViewController:(UIPageViewController *)pageViewController willTransitionToViewControllers:(NSArray *)pendingViewControllers {
    _isPageAnimating = YES;
    self.view.userInteractionEnabled = NO;
    if (_pageWillTransition) {
        _pageWillTransition(pageViewController);
    }
    [self hideAllControlItems];
}

#pragma mark - 页面手势的响应事件
#if 1
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event{
    [super touchesEnded:touches withEvent:event];
    if (!_mindView.hidden) {
        _mindView.hidden = YES;
        return;
    }
    [self hideControlPanel:_isControlPanelShowing];
    if (_isControlPanelShowing) {
        [self hideAllControlItems];
    }
}

- (void)hideControlMoreBar:(BOOL)hide animate:(BOOL)animate{
    CGRect frame = _controlMoreBar.frame;
    frame.origin.y = hide?-frame.size.height:0+64;
    NSTimeInterval duration = animate?0.25:0;
    [UIView animateWithDuration:duration animations:^{
        _controlMoreBar.frame = frame;
    }completion:^(BOOL finished) {
        _isControlMoreBarShowing = !hide;
    }];
}

- (void)hideControlPanel:(BOOL)hide{
//    [self.view bringSubviewToFront:_controlMoreBar];
    self.view.userInteractionEnabled = NO;
    if (!hide) {
        // 先让状态栏出来，安全区（Duo 的圆环、刘海）才会更新，顶栏按更新后的高度滑进来
        _isStatusBarShowing = YES;
        [self.fatherController setNeedsStatusBarAppearanceUpdate];
        [self.view layoutIfNeeded];
    }
    [self markControlItem:_controlPanel shown:!hide];
    [self markControlItem:_controlNavigationBar shown:!hide];
    [self applySafeAreaToControlItem:_controlPanel];
    [self applySafeAreaToControlItem:_controlNavigationBar];

    CGRect frame = _controlPanel.frame;
    frame.origin.y = hide?self.view.frame.size.height:self.view.frame.size.height-frame.size.height;

    CGRect frame_nav = _controlNavigationBar.frame;
    frame_nav.origin.y = hide?-frame_nav.size.height:0;

    [UIView animateWithDuration:0.25 animations:^{
        _controlPanel.frame = frame;
        _controlNavigationBar.frame = frame_nav;
        [_controlPanel layoutIfNeeded];
        [_controlNavigationBar layoutIfNeeded];
    }completion:^(BOOL finished) {
        if (!_isPageAnimating/*!_isPageAnimating&&!_isDrawerShow&&!_isPageAnimating*/) {
            self.view.userInteractionEnabled = YES;
        }
        _isControlPanelShowing = !hide;
        _isStatusBarShowing = !hide;
        [self.fatherController setNeedsStatusBarAppearanceUpdate];
        for (UIViewController *viewController in _pageViewController.viewControllers) {
            viewController.view.userInteractionEnabled = !_isControlPanelShowing;
        }
    }];
}

- (void)hideAllControlItems{
    [self hideMindView:YES];
    [self hideControlPanel:YES];
    [self hideControlItem:_controlProgressView hide:YES];
    [self hideControlItem:_controlNightModeBar hide:YES];
    [self hideControlItem:_controlFontBar hide:YES];
    [self hideControlMoreBar:YES animate:NO];
}

- (void)hideControlItem:(UIView *)controlItem hide:(BOOL)hide{
    [self.view bringSubviewToFront:controlItem];
    self.view.userInteractionEnabled = NO;
    [self markControlItem:controlItem shown:!hide];
    [self applySafeAreaToControlItem:controlItem];
    CGRect frame = controlItem.frame;
    frame.origin.y = hide?self.view.frame.size.height:self.view.frame.size.height-frame.size.height;
    [UIView animateWithDuration:0.25 animations:^{
        controlItem.frame = frame;
        [controlItem layoutIfNeeded];
    }completion:^(BOOL finished) {
        if (!_isPageAnimating/*!_isPageAnimating&&!_isDrawerShow&&!_isPageAnimating*/) {
            self.view.userInteractionEnabled = YES;
        }
        
        for (UIViewController *viewController in _pageViewController.viewControllers) {
            viewController.view.userInteractionEnabled = !hide;
        }
    }];
}


- (void)panelClickWithType:(EpubControlPanelType)type{
    switch (type) {
        case EpubControlPanelTypeMenu:
        {
//            [self hideControlPanel:YES];
            [self hideAllControlItems];
            if (_menuShow) {
                _menuShow();
            }
        }
            break;
        case EpubControlPanelTypeProgress:
        {
            [self hideControlItem:_controlProgressView hide:NO];
        }
            break;
        case EpubControlPanelTypeDaynight:
        {
            [self hideControlItem:_controlNightModeBar hide:NO];
        }
            break;
        case EpubControlPanelTypeFont:
        {
            [self hideControlItem:_controlFontBar hide:NO];
        }
            break;
        default:
            break;
    }
}

- (void)mindViewDidSelected:(EpubMindViewAction)action{
    switch (action) {
        case EpubMindViewActionCopy:
        {
            [UIPasteboard generalPasteboard].string = _markModel.markContent;
        }
            break;
        case EpubMindViewActionMind:
        {
            [self hideMindView:YES];
            [self presentMindViewController];
        }
            break;
        case EpubMindViewActionShare:
        {
            
        }
            break;
        case EpubMindViewActionDelete:
        {
            [self hideMindView:YES];
//            [self showWaitHudWithTitle:nil];
            [EpubDataBase deleteMarkWithMarkModel:_markModel];
            
        }
            break;
            
        default:
            break;
    }
}

- (void)presentMindViewController{
    EpubMindViewController *mindViewController = [[EpubMindViewController alloc]init];
    mindViewController.markModel = _markModel;
    mindViewController.modalPresentationStyle=UIModalPresentationOverCurrentContext;
    //必要配置
    UIViewController *rootViewController = [UIApplication sharedApplication].keyWindow.rootViewController;
    rootViewController.modalPresentationStyle = UIModalPresentationCurrentContext;
    rootViewController.providesPresentationContextTransitionStyle = YES;
    rootViewController.definesPresentationContext = YES;
    
    [rootViewController presentViewController:mindViewController animated:YES completion:nil];    
}


- (void)addBookMark{
    [self hideControlMoreBar:YES animate:YES];
    EpubRenderViewController *curVC = _pageViewController.viewControllers.firstObject;
    EpubPage *pageModel = curVC.epubPage;
    BOOL insertResult = [EpubViewModel addBookMarkWithRange:pageModel.range epubPage:pageModel epubBookModel:_bookModel];
    if (insertResult) {
        NSLog(@"添加书签成功");
    }else{
        NSLog(@"书签已存在");
    }
}

- (BOOL)isBookHasBuyedWithChapter:(EpubChapter *)chapter{
    if (!_bookModel.isBuy&&_bookModel.freeChapNum<=chapter.playOrder) {
        NSLog(@"购买后可以查看后续章节");
        return NO;
    }
    return YES;
}

#endif

- (BOOL)prefersStatusBarHidden{
    return !_isStatusBarShowing;
}

- (UIStatusBarAnimation)preferredStatusBarUpdateAnimation{
    return UIStatusBarAnimationFade;
}

- (UIStatusBarStyle)preferredStatusBarStyle{
    //返回白色
    return UIStatusBarStyleLightContent;
}

- (void)dealloc{
    NSLog(@"000000000");
}

@end
