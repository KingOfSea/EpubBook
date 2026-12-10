
#import "EpubControlPanel.h"
#import "Masonry.h"
#import "EpubDefaultUtil.h"
@interface EpubControlPanel ()
@property (nonatomic, strong) UIButton *menuButton;
@property (nonatomic, strong) UIButton *progressButton;
@property (nonatomic, strong) UIButton *daynightButton;
@property (nonatomic, strong) UIButton *fontButton;

@end

@implementation EpubControlPanel{
    UIView *_contentView;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        [self setupContentView];
        
        if ([EpubDefaultUtil isNightMode]) {
            self.backgroundColor = EpubReadNightViewColor;
        }else{
            self.backgroundColor = [UIColor whiteColor];
        }
        _menuButton         = [self buttonWithImageName:@"read_menu" tag:100];
        _progressButton     = [self buttonWithImageName:@"read_progress" tag:101];
        _daynightButton     = [self buttonWithImageName:@"read_daynight" tag:102];
        _fontButton         = [self buttonWithImageName:@"read_font" tag:103];
        [self layoutAllSubveiws];
    }
    return self;
}

- (UIButton *)buttonWithImageName:(NSString *)imgName tag:(NSInteger)tag{
    UIButton *button = [[UIButton alloc]init];
    button.tag = tag;
    [button setImage:[UIImage imageNamed:imgName] forState:UIControlStateNormal];
    [button addTarget:self action:@selector(btn_click:) forControlEvents:UIControlEventTouchUpInside];
    [_contentView addSubview:button];
    return button;
}

- (void)btn_click:(UIButton *)button{
    if (_panelClick) {
        _panelClick(button.tag-100);
    }
}

/// 按钮都放在 contentView 里，contentView 贴着 layoutMargins。
/// 阅读页按安全区设置 layoutMargins（Duo 的状态栏圆环、底部横条等），背景色仍铺满整条
- (void)setupContentView{
    self.insetsLayoutMarginsFromSafeArea = NO;
    self.layoutMargins = UIEdgeInsetsZero;
    _contentView = [[UIView alloc] init];
    [self addSubview:_contentView];
    [_contentView mas_makeConstraints:^(MASConstraintMaker *make) {
        make.top.equalTo(self.mas_topMargin);
        make.left.equalTo(self.mas_leftMargin);
        make.bottom.equalTo(self.mas_bottomMargin);
        make.right.equalTo(self.mas_rightMargin);
    }];
}

- (void)layoutAllSubveiws{
    NSArray *subviews = @[_menuButton,_progressButton,_daynightButton,_fontButton];
    for (NSInteger index = 0; index<subviews.count; index++) {
        UIView *view = subviews[index];
        
        [view mas_makeConstraints:^(MASConstraintMaker *make) {
            make.top.bottom.equalTo(_contentView);
            if (index) {
                UIView *lastView = subviews[index-1];
                make.left.equalTo(lastView.mas_right);
            }else{
                make.left.equalTo(_contentView);
            }
            make.width.equalTo(_contentView).multipliedBy(0.25);
        }];
    }
}


@end
