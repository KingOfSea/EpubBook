//
//  EpubBookshelfViewController.m
//  EpubBook
//

#import "EpubBookshelfViewController.h"
#import "EpubLibraryManager.h"
#import "EpubWiFiTransferViewController.h"
#import "EpubReaderViewController.h"
#import "EpubPDFReaderViewController.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#pragma mark - 书格

@interface EpubBookCell : UICollectionViewCell
@property (nonatomic, strong) UIImageView *coverView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, copy) NSString *bookId;
@end

@implementation EpubBookCell

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        // 阴影放在外层，圆角裁剪放在图片上，两者不能放同一个 view
        UIView *shadow = [UIView new];
        shadow.translatesAutoresizingMaskIntoConstraints = NO;
        shadow.layer.shadowColor = UIColor.blackColor.CGColor;
        shadow.layer.shadowOpacity = 0.18;
        shadow.layer.shadowRadius = 6;
        shadow.layer.shadowOffset = CGSizeMake(0, 3);
        [self.contentView addSubview:shadow];

        _coverView = [UIImageView new];
        _coverView.translatesAutoresizingMaskIntoConstraints = NO;
        _coverView.contentMode = UIViewContentModeScaleAspectFill;
        _coverView.clipsToBounds = YES;
        _coverView.layer.cornerRadius = 6;
        _coverView.layer.cornerCurve = kCACornerCurveContinuous;
        _coverView.backgroundColor = UIColor.secondarySystemFillColor;
        [shadow addSubview:_coverView];

        _titleLabel = [UILabel new];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.textColor = UIColor.labelColor;
        _titleLabel.numberOfLines = 2;
        [self.contentView addSubview:_titleLabel];

        [NSLayoutConstraint activateConstraints:@[
            [shadow.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [shadow.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
            [shadow.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
            // 封面固定 3:4
            [shadow.heightAnchor constraintEqualToAnchor:shadow.widthAnchor multiplier:4.0 / 3.0],
            [_coverView.topAnchor constraintEqualToAnchor:shadow.topAnchor],
            [_coverView.bottomAnchor constraintEqualToAnchor:shadow.bottomAnchor],
            [_coverView.leadingAnchor constraintEqualToAnchor:shadow.leadingAnchor],
            [_coverView.trailingAnchor constraintEqualToAnchor:shadow.trailingAnchor],
            [_titleLabel.topAnchor constraintEqualToAnchor:shadow.bottomAnchor constant:8],
            [_titleLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
            [_titleLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
        ]];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
    }
    return self;
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:0.15 animations:^{
        self.contentView.transform = highlighted ? CGAffineTransformMakeScale(0.96, 0.96) : CGAffineTransformIdentity;
    }];
}

@end

#pragma mark - 空书架

@interface EpubEmptyShelfView : UIView
@property (nonatomic, strong) UIButton *filesButton;
@property (nonatomic, strong) UIButton *wifiButton;
@end

@implementation EpubEmptyShelfView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        UIImageView *icon = [[UIImageView alloc] initWithImage:
                             [UIImage systemImageNamed:@"books.vertical"
                                     withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:56 weight:UIImageSymbolWeightLight]]];
        icon.tintColor = UIColor.tertiaryLabelColor;

        UILabel *title = [UILabel new];
        title.text = @"书架还是空的";
        title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle3];
        title.adjustsFontForContentSizeCategory = YES;

        UILabel *detail = [UILabel new];
        detail.text = @"从「文件」里选 EPUB 或 PDF，或者用电脑通过 Wi-Fi 传过来。\n在其它 App 里点「分享 → EpubBook」也能直接加入书架。";
        detail.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        detail.adjustsFontForContentSizeCategory = YES;
        detail.textColor = UIColor.secondaryLabelColor;
        detail.textAlignment = NSTextAlignmentCenter;
        detail.numberOfLines = 0;

        UIButtonConfiguration *filled = [UIButtonConfiguration filledButtonConfiguration];
        filled.title = @"从文件导入";
        filled.image = [UIImage systemImageNamed:@"folder"];
        filled.imagePadding = 6;
        filled.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        _filesButton = [UIButton buttonWithConfiguration:filled primaryAction:nil];

        UIButtonConfiguration *tinted = [UIButtonConfiguration tintedButtonConfiguration];
        tinted.title = @"Wi-Fi 传书";
        tinted.image = [UIImage systemImageNamed:@"wifi"];
        tinted.imagePadding = 6;
        tinted.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        _wifiButton = [UIButton buttonWithConfiguration:tinted primaryAction:nil];

        UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[_filesButton, _wifiButton]];
        buttons.axis = UILayoutConstraintAxisVertical;
        buttons.spacing = 10;

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[icon, title, detail, buttons]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.spacing = 12;
        [stack setCustomSpacing:24 afterView:detail];
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:stack];

        [NSLayoutConstraint activateConstraints:@[
            [stack.centerYAnchor constraintEqualToAnchor:self.centerYAnchor constant:-30],
            [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:32],
            [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-32],
            [buttons.widthAnchor constraintEqualToConstant:220],
        ]];
    }
    return self;
}

@end

#pragma mark - 书架

@interface EpubBookshelfViewController () <UICollectionViewDataSource, UICollectionViewDelegate,
                                           UIDocumentPickerDelegate, UICollectionViewDropDelegate>
@property (nonatomic, strong) UICollectionView *collectionView;
@property (nonatomic, strong) EpubEmptyShelfView *emptyView;
@property (nonatomic, copy) NSArray<EpubBookModel *> *books;
@property (nonatomic, strong) NSMutableArray<NSArray<NSURL *> *> *pendingURLs;
@end

@implementation EpubBookshelfViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"书架";
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.navigationController.navigationBar.prefersLargeTitles = YES;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;

    [self setupAddMenu];
    [self setupCollectionView];
    [self setupEmptyView];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reload)
                                                 name:EpubLibraryDidChangeNotification object:nil];
    [[EpubLibraryManager shared] seedSampleBookIfNeeded];
    [self reload];

    // App 还没启动完、书架还没出来时送来的文件，等到这里再导入
    for (NSArray<NSURL *> *urls in self.pendingURLs) {
        [self importURLs:urls];
    }
    self.pendingURLs = nil;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // 阅读页会隐藏导航栏，回来时恢复
    [self.navigationController setNavigationBarHidden:NO animated:animated];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

#pragma mark 布局

- (void)setupAddMenu {
    __weak typeof(self) weakSelf = self;
    UIAction *files = [UIAction actionWithTitle:@"从文件导入"
                                          image:[UIImage systemImageNamed:@"folder"]
                                     identifier:nil
                                        handler:^(UIAction *action) { [weakSelf presentDocumentPicker]; }];
    UIAction *wifi = [UIAction actionWithTitle:@"Wi-Fi 传书"
                                         image:[UIImage systemImageNamed:@"wifi"]
                                    identifier:nil
                                       handler:^(UIAction *action) { [weakSelf presentWiFiTransfer]; }];
    UIMenu *menu = [UIMenu menuWithTitle:@"添加书籍" children:@[files, wifi]];
    UIBarButtonItem *add = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"plus"] menu:menu];
    add.accessibilityLabel = @"添加书籍";
    self.navigationItem.rightBarButtonItem = add;
}

- (UICollectionViewLayout *)makeLayout {
    return [[UICollectionViewCompositionalLayout alloc] initWithSectionProvider:
            ^NSCollectionLayoutSection *(NSInteger section, id<NSCollectionLayoutEnvironment> env) {
        // 每本书至少 100pt 宽：普通 iPhone 3 列，横屏和 iPad 自动增加
        CGFloat width = env.container.effectiveContentSize.width;
        CGFloat inset = 20, spacing = 18;
        NSInteger columns = MAX(3, (NSInteger)floor((width - inset * 2 + spacing) / (100 + spacing)));
        columns = MIN(columns, 8);

        NSCollectionLayoutSize *itemSize =
            [NSCollectionLayoutSize sizeWithWidthDimension:[NSCollectionLayoutDimension fractionalWidthDimension:1.0 / columns]
                                           heightDimension:[NSCollectionLayoutDimension estimatedDimension:200]];
        NSCollectionLayoutItem *item = [NSCollectionLayoutItem itemWithLayoutSize:itemSize];
        item.contentInsets = NSDirectionalEdgeInsetsMake(0, spacing / 2, 0, spacing / 2);

        NSCollectionLayoutSize *groupSize =
            [NSCollectionLayoutSize sizeWithWidthDimension:[NSCollectionLayoutDimension fractionalWidthDimension:1]
                                           heightDimension:[NSCollectionLayoutDimension estimatedDimension:200]];
        // 项目最低支持 iOS 15，用 subitems 写法（按 item 宽度自动铺满一行）
        NSCollectionLayoutGroup *group = [NSCollectionLayoutGroup horizontalGroupWithLayoutSize:groupSize
                                                                                       subitems:@[item]];

        NSCollectionLayoutSection *layoutSection = [NSCollectionLayoutSection sectionWithGroup:group];
        layoutSection.interGroupSpacing = 26;
        layoutSection.contentInsets = NSDirectionalEdgeInsetsMake(12, inset - spacing / 2, 32, inset - spacing / 2);
        return layoutSection;
    }];
}

- (void)setupCollectionView {
    self.collectionView = [[UICollectionView alloc] initWithFrame:self.view.bounds collectionViewLayout:[self makeLayout]];
    self.collectionView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.collectionView.backgroundColor = UIColor.systemBackgroundColor;
    self.collectionView.alwaysBounceVertical = YES;
    self.collectionView.dataSource = self;
    self.collectionView.delegate = self;
    self.collectionView.dropDelegate = self;   // iPad 分屏时可以从「文件」直接拖书进来
    [self.collectionView registerClass:EpubBookCell.class forCellWithReuseIdentifier:@"book"];
    [self.view addSubview:self.collectionView];
}

- (void)setupEmptyView {
    self.emptyView = [[EpubEmptyShelfView alloc] initWithFrame:self.view.bounds];
    self.emptyView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.emptyView.hidden = YES;
    __weak typeof(self) weakSelf = self;
    [self.emptyView.filesButton addAction:[UIAction actionWithHandler:^(UIAction *a) { [weakSelf presentDocumentPicker]; }]
                         forControlEvents:UIControlEventTouchUpInside];
    [self.emptyView.wifiButton addAction:[UIAction actionWithHandler:^(UIAction *a) { [weakSelf presentWiFiTransfer]; }]
                        forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.emptyView];
}

- (void)reload {
    self.books = [[EpubLibraryManager shared] allBooks];
    [self.collectionView reloadData];
    self.emptyView.hidden = self.books.count > 0;
}

#pragma mark 数据源

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    return self.books.count;
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    EpubBookCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"book" forIndexPath:indexPath];
    EpubBookModel *book = self.books[indexPath.item];
    cell.bookId = book.bookId;
    cell.titleLabel.text = book.bookName;
    cell.accessibilityLabel = book.bookName;
    cell.coverView.image = nil;

    // 封面在后台读，避免滚动卡顿；回来时检查格子是否已被复用
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        UIImage *cover = [[EpubLibraryManager shared] coverForBook:book];
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([cell.bookId isEqualToString:book.bookId]) {
                cell.coverView.image = cover;
            }
        });
    });
    return cell;
}

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    [collectionView deselectItemAtIndexPath:indexPath animated:YES];
    [self openBook:self.books[indexPath.item]];
}

- (UIContextMenuConfiguration *)collectionView:(UICollectionView *)collectionView
    contextMenuConfigurationForItemsAtIndexPaths:(NSArray<NSIndexPath *> *)indexPaths
                                           point:(CGPoint)point {
    if (indexPaths.count != 1) return nil;
    EpubBookModel *book = self.books[indexPaths.firstObject.item];
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil
                                                    actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
        UIAction *open = [UIAction actionWithTitle:@"打开" image:[UIImage systemImageNamed:@"book"] identifier:nil
                                           handler:^(UIAction *a) { [weakSelf openBook:book]; }];
        UIAction *share = [UIAction actionWithTitle:@"分享" image:[UIImage systemImageNamed:@"square.and.arrow.up"] identifier:nil
                                            handler:^(UIAction *a) { [weakSelf shareBook:book]; }];
        UIAction *remove = [UIAction actionWithTitle:@"从书架删除" image:[UIImage systemImageNamed:@"trash"] identifier:nil
                                             handler:^(UIAction *a) { [weakSelf confirmDeleteBook:book]; }];
        remove.attributes = UIMenuElementAttributesDestructive;
        return [UIMenu menuWithTitle:book.bookName ?: @"" children:@[open, share, remove]];
    }];
}

#pragma mark 书的操作

- (void)openBook:(EpubBookModel *)book {
    // 书架上的对象可能是旧的：上次阅读页把进度存进了数据库，但书架没有重新加载。
    // 用旧对象打开，markBookOpened 会把旧进度整条写回数据库，覆盖掉真实进度
    book = [EpubDataBase bookModelWithBookId:book.bookId] ?: book;
    if (![[EpubLibraryManager shared] hasUnzippedBook:book]) {
        [self showAlertWithTitle:@"打不开这本书" message:@"书的文件已经不在了，可以删掉后重新导入。"];
        return;
    }
    [[EpubLibraryManager shared] markBookOpened:book];
    if ([[EpubLibraryManager shared] formatOfBook:book] == EpubBookFormatPDF) {
        EpubPDFReaderViewController *reader = [EpubPDFReaderViewController new];
        reader.bookModel = book;
        [self.navigationController pushViewController:reader animated:YES];
        return;
    }
    EpubReaderViewController *reader = [EpubReaderViewController new];
    reader.bookModel = book;
    [self.navigationController pushViewController:reader animated:YES];
}

- (void)shareBook:(EpubBookModel *)book {
    NSString *src = [[EpubLibraryManager shared] filePathForBook:book];
    // 用书名做文件名，对方收到的不是一串哈希
    NSString *name = [[book.bookName stringByReplacingOccurrencesOfString:@"/" withString:@"-"]
                      stringByAppendingPathExtension:src.pathExtension];
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:name];
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
    [[NSFileManager defaultManager] copyItemAtPath:src toPath:tmp error:nil];

    UIActivityViewController *vc = [[UIActivityViewController alloc] initWithActivityItems:@[[NSURL fileURLWithPath:tmp]]
                                                                     applicationActivities:nil];
    NSUInteger index = [self.books indexOfObject:book];
    UICollectionViewCell *cell = index == NSNotFound ? nil
        : [self.collectionView cellForItemAtIndexPath:[NSIndexPath indexPathForItem:index inSection:0]];
    vc.popoverPresentationController.sourceView = cell ?: self.view;
    vc.popoverPresentationController.sourceRect = cell ? cell.bounds : self.view.bounds;
    [self presentViewController:vc animated:YES completion:nil];
}

- (void)confirmDeleteBook:(EpubBookModel *)book {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"删除《%@》？", book.bookName]
                                                                   message:@"书的文件会从手机上删除，书签和想法保留。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        [[EpubLibraryManager shared] deleteBook:book error:nil];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark 导入：文件

- (void)presentDocumentPicker {
    NSMutableArray<UTType *> *types = [NSMutableArray array];
    UTType *epub = [UTType typeWithIdentifier:@"org.idpf.epub-container"];
    if (epub) [types addObject:epub];
    [types addObject:UTTypePDF];
    // 有些网盘给 EPUB 标的是普通 zip 或通用数据，放宽一点，交给导入时校验
    [types addObject:UTTypeZIP];
    [types addObject:UTTypeData];

    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:YES];
    picker.allowsMultipleSelection = YES;
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    [self importURLs:urls];
}

#pragma mark 导入：Wi-Fi

- (void)presentWiFiTransfer {
    EpubWiFiTransferViewController *vc = [EpubWiFiTransferViewController new];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.sheetPresentationController.detents = @[UISheetPresentationControllerDetent.largeDetent];
    [self presentViewController:nav animated:YES completion:nil];
}

#pragma mark 导入：拖放（iPad）

- (BOOL)collectionView:(UICollectionView *)collectionView canHandleDropSession:(id<UIDropSession>)session {
    return [session hasItemsConformingToTypeIdentifiers:@[@"org.idpf.epub-container", UTTypePDF.identifier, UTTypeZIP.identifier]];
}

- (UICollectionViewDropProposal *)collectionView:(UICollectionView *)collectionView
                            dropSessionDidUpdate:(id<UIDropSession>)session
                        withDestinationIndexPath:(NSIndexPath *)destinationIndexPath {
    return [[UICollectionViewDropProposal alloc] initWithDropOperation:UIDropOperationCopy];
}

- (void)collectionView:(UICollectionView *)collectionView performDropWithCoordinator:(id<UICollectionViewDropCoordinator>)coordinator {
    for (id<UICollectionViewDropItem> item in coordinator.items) {
        NSItemProvider *provider = item.dragItem.itemProvider;
        NSString *type = UTTypeZIP.identifier;
        NSString *ext = @"epub";
        if ([provider hasItemConformingToTypeIdentifier:@"org.idpf.epub-container"]) {
            type = @"org.idpf.epub-container";
        } else if ([provider hasItemConformingToTypeIdentifier:UTTypePDF.identifier]) {
            type = UTTypePDF.identifier;
            ext = @"pdf";
        }
        NSString *suggested = provider.suggestedName;
        [provider loadFileRepresentationForTypeIdentifier:type completionHandler:^(NSURL *url, NSError *error) {
            // url 只在回调里有效，先读出来再回主线程
            NSData *data = url ? [NSData dataWithContentsOfURL:url] : nil;
            // suggestedName 通常不带扩展名，有的 App 会带上，别加成 xxx.pdf.pdf
            NSString *name = url.lastPathComponent;
            if (suggested.length) {
                name = [suggested.pathExtension.lowercaseString isEqualToString:ext] ? suggested
                                                                                    : [suggested stringByAppendingPathExtension:ext];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (data == nil) {
                    [self showToast:@"没能读取拖进来的文件" success:NO];
                    return;
                }
                NSError *importError = nil;
                EpubBookModel *book = [[EpubLibraryManager shared] importData:data fileName:name error:&importError];
                [self showImportResults:book ? @[book] : @[] failures:book ? @[] : @[importError]];
            });
        }];
    }
}

#pragma mark 导入：统一入口

- (void)importURLs:(NSArray<NSURL *> *)urls {
    if (urls.count == 0) return;
    if (!self.isViewLoaded) {
        if (!self.pendingURLs) self.pendingURLs = [NSMutableArray array];
        [self.pendingURLs addObject:urls];
        return;
    }
    // 已经在阅读或者别的页面时，先回到书架，让用户看到书放进来了
    if (self.navigationController.topViewController != self) {
        [self.navigationController popToViewController:self animated:YES];
    }
    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    [spinner startAnimating];
    UIBarButtonItem *addItem = self.navigationItem.rightBarButtonItem;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithCustomView:spinner];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<NSData *> *datas = [NSMutableArray array];
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        NSMutableArray<NSError *> *failures = [NSMutableArray array];
        for (NSURL *url in urls) {
            BOOL scoped = [url startAccessingSecurityScopedResource];
            NSError *readError = nil;
            NSData *data = [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:&readError];
            if (scoped) [url stopAccessingSecurityScopedResource];
            if (data) {
                [datas addObject:data];
                [names addObject:url.lastPathComponent];
            } else {
                [failures addObject:[NSError errorWithDomain:@"EpubLibrary" code:1 userInfo:@{
                    NSLocalizedDescriptionKey: [NSString stringWithFormat:@"%@：读不到这个文件", url.lastPathComponent]}]];
            }
            [self removeInboxCopy:url];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            NSMutableArray<EpubBookModel *> *imported = [NSMutableArray array];
            for (NSUInteger i = 0; i < datas.count; i++) {
                NSError *error = nil;
                EpubBookModel *book = [[EpubLibraryManager shared] importData:datas[i] fileName:names[i] error:&error];
                if (book) {
                    [imported addObject:book];
                } else {
                    [failures addObject:[NSError errorWithDomain:error.domain code:error.code userInfo:@{
                        NSLocalizedDescriptionKey: [NSString stringWithFormat:@"%@：%@", names[i], error.localizedDescription]}]];
                }
            }
            self.navigationItem.rightBarButtonItem = addItem;
            [self showImportResults:imported failures:failures];
        });
    });
}

/// 其它 App「拷贝到 EpubBook」时，系统先把文件放进 Documents/Inbox。导入后删掉这份副本
- (void)removeInboxCopy:(NSURL *)url {
    NSString *inbox = [[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject]
                       stringByAppendingPathComponent:@"Inbox"];
    if ([url.path hasPrefix:inbox]) {
        [[NSFileManager defaultManager] removeItemAtURL:url error:nil];
    }
}

- (void)showImportResults:(NSArray<EpubBookModel *> *)imported failures:(NSArray<NSError *> *)failures {
    if (imported.count) {
        [self scrollToBook:imported.firstObject];
    }
    if (failures.count == 0) {
        if (imported.count == 1) {
            [self showToast:[NSString stringWithFormat:@"《%@》已加入书架", imported.firstObject.bookName] success:YES];
        } else if (imported.count > 1) {
            [self showToast:[NSString stringWithFormat:@"%lu 本书已加入书架", (unsigned long)imported.count] success:YES];
        }
        return;
    }
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSError *error in failures) {
        [lines addObject:error.localizedDescription ?: @"导入失败"];
    }
    NSString *title = imported.count
        ? [NSString stringWithFormat:@"导入了 %lu 本，%lu 本失败", (unsigned long)imported.count, (unsigned long)failures.count]
        : @"导入失败";
    [self showAlertWithTitle:title message:[lines componentsJoinedByString:@"\n"]];
}

- (void)scrollToBook:(EpubBookModel *)book {
    NSUInteger index = [self.books indexOfObjectPassingTest:^BOOL(EpubBookModel *b, NSUInteger idx, BOOL *stop) {
        return [b.bookId isEqualToString:book.bookId];
    }];
    if (index == NSNotFound) return;
    NSIndexPath *path = [NSIndexPath indexPathForItem:index inSection:0];
    [self.collectionView scrollToItemAtIndexPath:path atScrollPosition:UICollectionViewScrollPositionCenteredVertically animated:YES];
}

#pragma mark 提示

- (void)showAlertWithTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    UIViewController *presenter = self;
    while (presenter.presentedViewController) presenter = presenter.presentedViewController;
    [presenter presentViewController:alert animated:YES completion:nil];
}

- (void)showToast:(NSString *)text success:(BOOL)success {
    UIView *host = self.view.window ?: self.view;
    UIView *toast = [UIView new];
    toast.backgroundColor = [UIColor.labelColor colorWithAlphaComponent:0.88];
    toast.layer.cornerRadius = 20;
    toast.translatesAutoresizingMaskIntoConstraints = NO;

    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:success ? @"checkmark.circle.fill" : @"exclamationmark.circle.fill"]];
    icon.tintColor = success ? UIColor.systemGreenColor : UIColor.systemOrangeColor;
    UILabel *label = [UILabel new];
    label.text = text;
    label.textColor = UIColor.systemBackgroundColor;
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    label.numberOfLines = 2;
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[icon, label]];
    stack.spacing = 8;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [toast addSubview:stack];
    [host addSubview:toast];

    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:toast.topAnchor constant:10],
        [stack.bottomAnchor constraintEqualToAnchor:toast.bottomAnchor constant:-10],
        [stack.leadingAnchor constraintEqualToAnchor:toast.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:toast.trailingAnchor constant:-16],
        [toast.centerXAnchor constraintEqualToAnchor:host.centerXAnchor],
        [toast.leadingAnchor constraintGreaterThanOrEqualToAnchor:host.leadingAnchor constant:16],
        [toast.bottomAnchor constraintEqualToAnchor:host.safeAreaLayoutGuide.bottomAnchor constant:-24],
    ]];
    toast.alpha = 0;
    toast.transform = CGAffineTransformMakeTranslation(0, 12);
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, text);
    [UIView animateWithDuration:0.25 animations:^{
        toast.alpha = 1;
        toast.transform = CGAffineTransformIdentity;
    } completion:^(BOOL finished) {
        [UIView animateWithDuration:0.25 delay:2.2 options:0 animations:^{
            toast.alpha = 0;
        } completion:^(BOOL done) {
            [toast removeFromSuperview];
        }];
    }];
}

@end
