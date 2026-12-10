//
//  EpubWiFiTransferViewController.m
//  EpubBook
//

#import "EpubWiFiTransferViewController.h"
#import "EpubWiFiTransferServer.h"
#import "EpubLibraryManager.h"

@interface EpubWiFiTransferViewController () <EpubWiFiTransferServerDelegate, UITableViewDataSource>
@property (nonatomic, strong) EpubWiFiTransferServer *server;
@property (nonatomic, strong) UIImageView *statusIcon;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIButton *addressButton;
@property (nonatomic, strong) UILabel *hintLabel;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *events;   // @{@"title":, @"ok":}
@end

@implementation EpubWiFiTransferViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Wi-Fi 传书";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.events = [NSMutableArray array];
    // 不用系统的 Done：App 没有中文本地化，系统按钮会显示英文 "Done"
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"完成" style:UIBarButtonItemStyleDone target:self action:@selector(done)];

    [self setupViews];

    self.server = [EpubWiFiTransferServer new];
    self.server.delegate = self;
    [self.server start];
    [self updateStatus];

    // 传书时不要锁屏：锁屏后服务会被系统挂起，上传会中断
    [UIApplication sharedApplication].idleTimerDisabled = YES;
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (self.isBeingDismissed || self.navigationController.isBeingDismissed) {
        [self.server stop];
        [UIApplication sharedApplication].idleTimerDisabled = NO;
    }
}

- (void)done {
    [self.server stop];
    [UIApplication sharedApplication].idleTimerDisabled = NO;
    [self dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark 布局

- (void)setupViews {
    UIView *card = [UIView new];
    card.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    card.layer.cornerRadius = 16;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:card];

    self.statusIcon = [UIImageView new];
    self.statusIcon.contentMode = UIViewContentModeScaleAspectFit;
    self.statusIcon.preferredSymbolConfiguration =
        [UIImageSymbolConfiguration configurationWithPointSize:44 weight:UIImageSymbolWeightMedium];

    self.statusLabel = [UILabel new];
    self.statusLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    self.statusLabel.adjustsFontForContentSizeCategory = YES;
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusLabel.numberOfLines = 0;

    UIButtonConfiguration *config = [UIButtonConfiguration tintedButtonConfiguration];
    config.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    config.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attrs) {
        NSMutableDictionary *m = [attrs mutableCopy];
        m[NSFontAttributeName] = [UIFont monospacedSystemFontOfSize:20 weight:UIFontWeightSemibold];
        return m;
    };
    config.image = [UIImage systemImageNamed:@"doc.on.doc"];
    config.imagePlacement = NSDirectionalRectEdgeTrailing;
    config.imagePadding = 8;
    config.contentInsets = NSDirectionalEdgeInsetsMake(12, 16, 12, 16);
    self.addressButton = [UIButton buttonWithConfiguration:config primaryAction:nil];
    self.addressButton.accessibilityHint = @"点按复制地址";
    [self.addressButton addTarget:self action:@selector(copyAddress) forControlEvents:UIControlEventTouchUpInside];

    self.hintLabel = [UILabel new];
    self.hintLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    self.hintLabel.adjustsFontForContentSizeCategory = YES;
    self.hintLabel.textColor = UIColor.secondaryLabelColor;
    self.hintLabel.textAlignment = NSTextAlignmentCenter;
    self.hintLabel.numberOfLines = 0;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[self.statusIcon, self.statusLabel, self.addressButton, self.hintLabel]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:stack];

    UILabel *listTitle = [UILabel new];
    listTitle.text = @"本次收到";
    listTitle.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    listTitle.textColor = UIColor.secondaryLabelColor;
    listTitle.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:listTitle];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView.dataSource = self;
    self.tableView.allowsSelection = NO;
    self.tableView.backgroundColor = UIColor.clearColor;
    [self.tableView registerClass:UITableViewCell.class forCellReuseIdentifier:@"event"];
    [self.view addSubview:self.tableView];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [card.topAnchor constraintEqualToAnchor:safe.topAnchor constant:16],
        [card.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
        [card.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor constant:24],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-20],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-20],

        [listTitle.topAnchor constraintEqualToAnchor:card.bottomAnchor constant:24],
        [listTitle.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],

        [self.tableView.topAnchor constraintEqualToAnchor:listTitle.bottomAnchor constant:-4],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
}

#pragma mark 状态

- (void)updateStatus {
    NSString *address = self.server.address;
    if (self.server.isRunning && address) {
        self.statusIcon.image = [UIImage systemImageNamed:@"wifi"];
        self.statusIcon.tintColor = UIColor.systemGreenColor;
        self.statusLabel.text = @"在电脑浏览器中打开";
        self.addressButton.hidden = NO;
        UIButtonConfiguration *config = self.addressButton.configuration;
        config.title = address;
        self.addressButton.configuration = config;
        self.hintLabel.text = @"手机和电脑要连在同一个 Wi-Fi 下。\n传书期间请停留在这个页面，不要锁屏。";
    } else if (self.server.isRunning) {
        self.statusIcon.image = [UIImage systemImageNamed:@"wifi.slash"];
        self.statusIcon.tintColor = UIColor.systemOrangeColor;
        self.statusLabel.text = @"没有连接 Wi-Fi";
        self.addressButton.hidden = YES;
        self.hintLabel.text = @"请先在「设置」里连接 Wi-Fi，再回到这个页面。";
    } else if (self.server.lastError) {
        self.statusIcon.image = [UIImage systemImageNamed:@"exclamationmark.triangle"];
        self.statusIcon.tintColor = UIColor.systemRedColor;
        self.statusLabel.text = self.server.lastError;
        self.addressButton.hidden = YES;
        self.hintLabel.text = @"关闭这个页面后重新打开试试。";
    } else {
        self.statusIcon.image = [UIImage systemImageNamed:@"antenna.radiowaves.left.and.right"];
        self.statusIcon.tintColor = UIColor.secondaryLabelColor;
        self.statusLabel.text = @"正在启动…";
        self.addressButton.hidden = YES;
        self.hintLabel.text = @"第一次使用时，系统会询问是否允许访问本地网络，请选择「允许」。";
    }
}

- (void)copyAddress {
    if (self.server.address.length == 0) return;
    [UIPasteboard generalPasteboard].string = self.server.address;
    UIButtonConfiguration *config = self.addressButton.configuration;
    config.image = [UIImage systemImageNamed:@"checkmark"];
    self.addressButton.configuration = config;
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, @"地址已复制");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIButtonConfiguration *c = self.addressButton.configuration;
        c.image = [UIImage systemImageNamed:@"doc.on.doc"];
        self.addressButton.configuration = c;
    });
}

#pragma mark 服务回调

- (void)transferServerStateDidChange:(EpubWiFiTransferServer *)server {
    [self updateStatus];
}

- (void)transferServer:(EpubWiFiTransferServer *)server didImportBook:(EpubBookModel *)book {
    [self addEvent:book.bookName ok:YES];
}

- (void)transferServer:(EpubWiFiTransferServer *)server didFailWithFileName:(NSString *)name error:(NSError *)error {
    [self addEvent:[NSString stringWithFormat:@"%@：%@", name, error.localizedDescription] ok:NO];
}

- (void)addEvent:(NSString *)title ok:(BOOL)ok {
    BOOL wasEmpty = self.events.count == 0;
    [self.events insertObject:@{@"title": title ?: @"", @"ok": @(ok)} atIndex:0];
    NSIndexPath *top = [NSIndexPath indexPathForRow:0 inSection:0];
    if (wasEmpty) {
        // 原来那一行是「还没有收到书」的占位，行数不变，只能替换，不能插入
        [self.tableView reloadRowsAtIndexPaths:@[top] withRowAnimation:UITableViewRowAnimationFade];
    } else {
        [self.tableView insertRowsAtIndexPaths:@[top] withRowAnimation:UITableViewRowAnimationTop];
    }
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification,
                                    ok ? [NSString stringWithFormat:@"收到《%@》", title] : title);
}

#pragma mark 列表

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return MAX(self.events.count, 1);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"event" forIndexPath:indexPath];
    UIListContentConfiguration *content = [UIListContentConfiguration cellConfiguration];
    if (self.events.count == 0) {
        content.text = @"还没有收到书";
        content.textProperties.color = UIColor.tertiaryLabelColor;
        content.image = nil;
    } else {
        NSDictionary *event = self.events[indexPath.row];
        BOOL ok = [event[@"ok"] boolValue];
        content.text = event[@"title"];
        content.textProperties.numberOfLines = 2;
        content.image = [UIImage systemImageNamed:ok ? @"checkmark.circle.fill" : @"xmark.circle.fill"];
        content.imageProperties.tintColor = ok ? UIColor.systemGreenColor : UIColor.systemRedColor;
    }
    cell.contentConfiguration = content;
    return cell;
}

@end
