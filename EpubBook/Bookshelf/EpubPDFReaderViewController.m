//
//  EpubPDFReaderViewController.m
//  EpubBook
//

#import "EpubPDFReaderViewController.h"
#import "EpubLibraryManager.h"
#import <PDFKit/PDFKit.h>

#pragma mark - 目录

/// PDF 自带的书签目录，展开成一维列表，用缩进表示层级
@interface EpubPDFOutlineViewController : UITableViewController
@property (nonatomic, copy) NSArray<PDFOutline *> *items;
@property (nonatomic, copy) NSArray<NSNumber *> *levels;
@property (nonatomic, copy) void (^onSelect)(PDFOutline *item);
@end

@implementation EpubPDFOutlineViewController

- (instancetype)initWithRoot:(PDFOutline *)root {
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        NSMutableArray *items = [NSMutableArray array];
        NSMutableArray *levels = [NSMutableArray array];
        [self collect:root level:0 items:items levels:levels];
        _items = items;
        _levels = levels;
    }
    return self;
}

- (void)collect:(PDFOutline *)node level:(NSInteger)level items:(NSMutableArray *)items levels:(NSMutableArray *)levels {
    for (NSUInteger i = 0; i < node.numberOfChildren; i++) {
        PDFOutline *child = [node childAtIndex:i];
        [items addObject:child];
        [levels addObject:@(level)];
        [self collect:child level:level + 1 items:items levels:levels];
    }
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"目录";
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"关闭" style:UIBarButtonItemStyleDone target:self action:@selector(close)];
    [self.tableView registerClass:UITableViewCell.class forCellReuseIdentifier:@"c"];
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.items.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"c" forIndexPath:indexPath];
    PDFOutline *item = self.items[indexPath.row];
    UIListContentConfiguration *config = [UIListContentConfiguration valueCellConfiguration];
    config.text = item.label.length ? item.label : @"（无标题）";
    PDFPage *page = item.destination.page;
    if (page.label.length) config.secondaryText = page.label;
    config.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 16 * self.levels[indexPath.row].integerValue, 0, 0);
    cell.contentConfiguration = config;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    PDFOutline *item = self.items[indexPath.row];
    void (^onSelect)(PDFOutline *) = self.onSelect;
    [self dismissViewControllerAnimated:YES completion:^{
        if (onSelect) onSelect(item);
    }];
}

@end

#pragma mark - 阅读页

/// 和 EPUB 阅读器一致：宽度够放下左右两页时按书的方式对开显示
static CGFloat const EpubPDFTwoUpMinWidth = 628;

@interface EpubPDFReaderViewController () <UIGestureRecognizerDelegate>
@property (nonatomic, strong) PDFView *pdfView;
@property (nonatomic, strong) PDFDocument *document;
@property (nonatomic, strong) UILabel *pageLabel;
@property (nonatomic, assign) BOOL chromeHidden;
@property (nonatomic, assign) BOOL twoUpLayout;
@end

@implementation EpubPDFReaderViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.bookModel.bookName;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = UIColor.secondarySystemBackgroundColor;

    [self installPDFViewForWidth:self.view.bounds.size.width];

    // 页码胶囊，放在底部
    self.pageLabel = [UILabel new];
    self.pageLabel.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightMedium];
    self.pageLabel.textColor = UIColor.whiteColor;
    self.pageLabel.textAlignment = NSTextAlignmentCenter;
    self.pageLabel.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];
    self.pageLabel.layer.cornerRadius = 13;
    self.pageLabel.layer.masksToBounds = YES;
    self.pageLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.pageLabel];
    [NSLayoutConstraint activateConstraints:@[
        [self.pageLabel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [self.pageLabel.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-12],
        [self.pageLabel.heightAnchor constraintEqualToConstant:26],
        [self.pageLabel.widthAnchor constraintGreaterThanOrEqualToConstant:72],
    ]];

    // 点一下显示/隐藏导航栏和页码；和 PDFView 自己的手势（点链接、双击缩放）同时识别
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(toggleChrome)];
    tap.delegate = self;
    [self.pdfView addGestureRecognizer:tap];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(pageChanged:)
                                                 name:PDFViewPageChangedNotification object:self.pdfView];

    NSString *path = [[EpubLibraryManager shared] filePathForBook:self.bookModel];
    self.document = [[PDFDocument alloc] initWithURL:[NSURL fileURLWithPath:path]];
}

#pragma mark 单页 / 双页

/// 按当前宽度装好 PDFView。宽屏用两页对开（像翻开的书），窄屏一页。
/// 两种模式的视图配置差别大，切换时整个重建 PDFView，比改属性可靠
- (void)installPDFViewForWidth:(CGFloat)width {
    BOOL twoUp = width >= EpubPDFTwoUpMinWidth;

    NSUInteger pageIndex = 0;
    BOOL hadDocument = NO;
    if (self.pdfView.document) {
        hadDocument = YES;
        pageIndex = (NSUInteger)[self currentPageIndex];
    }

    if (self.pdfView) {
        [[NSNotificationCenter defaultCenter] removeObserver:self name:PDFViewPageChangedNotification object:self.pdfView];
        [self.pdfView removeFromSuperview];
    }

    PDFView *pdfView = [[PDFView alloc] initWithFrame:self.view.bounds];
    pdfView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    pdfView.backgroundColor = UIColor.secondarySystemBackgroundColor;
    pdfView.displayDirection = kPDFDisplayDirectionHorizontal;
    if (twoUp) {
        // 对开：第 1 页单独一屏，之后两页一对，和纸书一样。
        // 这种模式不能开 page view controller（它只支持单页），翻页靠 PDFView 自己的分页滚动
        pdfView.displayMode = kPDFDisplayTwoUp;
        pdfView.displaysAsBook = YES;
    } else {
        pdfView.displayMode = kPDFDisplaySinglePage;
        [pdfView usePageViewController:YES withViewOptions:nil];
    }
    pdfView.autoScales = YES;

    // 点一下显示/隐藏导航栏和页码；和 PDFView 自己的手势（点链接、双击缩放）同时识别
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(toggleChrome)];
    tap.delegate = self;
    [pdfView addGestureRecognizer:tap];

    if (twoUp) {
        // 对开模式不开 page view controller，PDFView 自己不翻页，左右滑动由这里处理：
        // 按一屏（两页）翻，和 EPUB 阅读器一致
        UISwipeGestureRecognizer *left = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(swipeLeftToNextPage)];
        left.direction = UISwipeGestureRecognizerDirectionLeft;
        left.delegate = self;
        [pdfView addGestureRecognizer:left];

        UISwipeGestureRecognizer *right = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(swipeRightToPreviousPage)];
        right.direction = UISwipeGestureRecognizerDirectionRight;
        right.delegate = self;
        [pdfView addGestureRecognizer:right];
    }

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(pageChanged:)
                                                 name:PDFViewPageChangedNotification object:pdfView];

    [self.view insertSubview:pdfView atIndex:0];
    self.pdfView = pdfView;
    self.twoUpLayout = twoUp;

    if (hadDocument) {
        pdfView.document = self.document;
        NSInteger count = (NSInteger)self.document.pageCount;
        if (pageIndex < (NSUInteger)count) {
            [pdfView goToPage:[self.document pageAtIndex:(NSUInteger)pageIndex]];
        }
    }
    [self updatePageLabel];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat width = self.view.bounds.size.width;
    if (width <= 0) return;
    if ((width >= EpubPDFTwoUpMinWidth) != self.twoUpLayout) {
        [self installPDFViewForWidth:width];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.pdfView.document) return;
    if (self.document == nil) {
        [self failWithMessage:@"这个 PDF 打不开，文件可能已经损坏。"];
    } else if (self.document.isLocked) {
        [self askPasswordWithHint:nil];
    } else {
        [self showDocument];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self saveProgress];
    // 书架的导航栏要正常显示
    [self.navigationController setNavigationBarHidden:NO animated:animated];
}

- (BOOL)prefersStatusBarHidden {
    return self.chromeHidden;
}

- (UIStatusBarAnimation)preferredStatusBarUpdateAnimation {
    return UIStatusBarAnimationFade;
}

#pragma mark 打开

- (void)showDocument {
    self.pdfView.document = self.document;
    NSInteger index = (NSInteger)self.bookModel.currentIndex;
    if (index > 0 && index < (NSInteger)self.document.pageCount) {
        [self.pdfView goToPage:[self.document pageAtIndex:index]];
    }
    if (self.document.outlineRoot.numberOfChildren > 0) {
        UIBarButtonItem *outline = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"list.bullet"]
                                                                    style:UIBarButtonItemStylePlain
                                                                   target:self action:@selector(showOutline)];
        outline.accessibilityLabel = @"目录";
        self.navigationItem.rightBarButtonItem = outline;
    }
    [self updatePageLabel];
}

- (void)askPasswordWithHint:(NSString *)hint {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"这个 PDF 有密码"
                                                                   message:hint ?: @"输入密码后才能阅读。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.secureTextEntry = YES;
        field.placeholder = @"密码";
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) {
        [weakSelf.navigationController popViewControllerAnimated:YES];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"打开" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *password = alert.textFields.firstObject.text ?: @"";
        if ([weakSelf.document unlockWithPassword:password]) {
            [weakSelf showDocument];
        } else {
            // 这个回调里弹窗还在做消失动画，马上再弹一个会收不到输入焦点，等前一个消失干净
            [weakSelf presentPasswordAlertWhenReady:@"密码不对，再试一次。" attempts:40];
        }
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)presentPasswordAlertWhenReady:(NSString *)hint attempts:(NSInteger)attempts {
    if (self.presentedViewController != nil && attempts > 0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self presentPasswordAlertWhenReady:hint attempts:attempts - 1];
        });
        return;
    }
    [self askPasswordWithHint:hint];
}

- (void)failWithMessage:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"打不开这本书"
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [weakSelf.navigationController popViewControllerAnimated:YES];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark 翻页与进度

/// 对开模式下，放大以后滑动应该用来平移页面，不再翻页
- (BOOL)canTurnPageBySwipe {
    return self.twoUpLayout && self.pdfView.document != nil &&
           self.pdfView.scaleFactor <= self.pdfView.scaleFactorForSizeToFit + 0.01;
}

- (void)swipeLeftToNextPage {
    if (![self canTurnPageBySwipe] || ![self.pdfView canGoToNextPage]) return;
    [self.pdfView goToNextPage:nil];
    [self updatePageLabel];
}

- (void)swipeRightToPreviousPage {
    if (![self canTurnPageBySwipe] || ![self.pdfView canGoToPreviousPage]) return;
    [self.pdfView goToPreviousPage:nil];
    [self updatePageLabel];
}

- (void)pageChanged:(NSNotification *)note {
    [self updatePageLabel];
}

- (NSInteger)currentPageIndex {
    PDFPage *page = self.pdfView.currentPage;
    return page ? (NSInteger)[self.document indexForPage:page] : 0;
}

/// 这一屏显示的页码范围（下标）。对开时 PDFView 的 currentPage 有时是左页、有时是右页，
/// 所以按书式配对规则统一推出左右页：第 1 页单独一屏，之后 (2,3)(4,5)… 两页一对（下标 1、2 一对）
- (NSRange)visiblePageRange {
    NSInteger index = [self currentPageIndex];
    NSInteger count = (NSInteger)self.document.pageCount;
    if (!self.twoUpLayout || count == 0 || index <= 0) return NSMakeRange(MAX(index, 0), 1);
    NSInteger left = index % 2 == 1 ? index : index - 1;
    NSInteger right = MIN(left + 1, count - 1);
    return NSMakeRange(left, right - left + 1);
}

/// 这一屏显示的最后一页：宽屏对开时是右页，读得最远的位置按它算
- (NSInteger)lastVisiblePageIndex {
    return NSMaxRange([self visiblePageRange]) - 1;
}

- (void)updatePageLabel {
    NSUInteger count = self.pdfView.document.pageCount;
    if (count == 0) {
        self.pageLabel.text = nil;
        self.pageLabel.hidden = YES;
        return;
    }
    NSRange range = [self visiblePageRange];
    NSInteger first = range.location;
    NSInteger last = NSMaxRange(range) - 1;
    if (last > first) {
        self.pageLabel.text = [NSString stringWithFormat:@"  %ld–%ld / %lu  ",
                               (long)first + 1, (long)last + 1, (unsigned long)count];
    } else {
        self.pageLabel.text = [NSString stringWithFormat:@"  %ld / %lu  ", (long)first + 1, (unsigned long)count];
    }
    self.pageLabel.hidden = self.chromeHidden;
}

- (void)saveProgress {
    if (self.pdfView.document == nil) return;
    NSInteger index = [self lastVisiblePageIndex];
    if (index == (NSInteger)self.bookModel.currentIndex) return;
    self.bookModel.currentIndex = index;
    [EpubDataBase updateBookWithBookModel:self.bookModel];
}

#pragma mark 界面

- (void)toggleChrome {
    self.chromeHidden = !self.chromeHidden;
    [self.navigationController setNavigationBarHidden:self.chromeHidden animated:YES];
    [UIView animateWithDuration:0.2 animations:^{
        self.pageLabel.alpha = self.chromeHidden ? 0 : 1;
        [self setNeedsStatusBarAppearanceUpdate];
    }];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

- (void)showOutline {
    EpubPDFOutlineViewController *vc = [[EpubPDFOutlineViewController alloc] initWithRoot:self.document.outlineRoot];
    __weak typeof(self) weakSelf = self;
    vc.onSelect = ^(PDFOutline *item) {
        if (item.destination) {
            [weakSelf.pdfView goToDestination:item.destination];
        } else if ([item.action isKindOfClass:PDFActionGoTo.class]) {
            [weakSelf.pdfView goToDestination:((PDFActionGoTo *)item.action).destination];
        }
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.sheetPresentationController.detents = @[UISheetPresentationControllerDetent.mediumDetent,
                                                UISheetPresentationControllerDetent.largeDetent];
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

@end
