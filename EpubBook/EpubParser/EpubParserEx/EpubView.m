
#import "EpubView.h"
#import "E_MagnifiterView.h"

#import "EpubDataBase.h"
#import "EpubNotificationHeader.h"
#import "CTFunction.h"


static dispatch_queue_t drawline_serial_queue(){
    static dispatch_queue_t epub_drawline_serial_queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        epub_drawline_serial_queue = dispatch_queue_create("com.unknown.epub.drawline.creation", DISPATCH_QUEUE_SERIAL);
    });
    return epub_drawline_serial_queue;
}


@interface EpubBadgeBtn : UIButton

@property (nonatomic, copy) UIColor *backColor;
@property (nonatomic, strong) CALayer *backLayer;
@property (nonatomic, strong) EpubBadgeModel *badgeModel;

@end



@implementation EpubBadgeBtn

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        
        
        CALayer *layer = [CALayer layer];
        layer.frame = CGRectMake(frame.size.width/2.0-7.5, frame.size.height/2.0-7.5, 15, 15);
        layer.cornerRadius = 7.5;
        layer.opacity = 0.7;
//        layer.backgroundColor = [EpubMindView mindView].lineColor.CGColor;
        [self.layer addSublayer:layer];
        _backLayer = layer;
        
        self.titleLabel.font = [UIFont systemFontOfSize:11];
        self.titleLabel.adjustsFontSizeToFitWidth = YES;
        [self setTitle:@"1" forState:UIControlStateNormal];
        
    }
    return self;
}

- (void)setBadgeModel:(EpubBadgeModel *)badgeModel{
    _badgeModel = badgeModel;
    if (!_badgeModel.isContainedMyMind) {
        _backLayer.backgroundColor = [UIColor lightGrayColor].CGColor;
        _backLayer.opacity = 1;
    }
}

- (void)setBackColor:(UIColor *)backColor{
    _backLayer.backgroundColor = backColor.CGColor;
}

@end

@interface EpubView ()<UIGestureRecognizerDelegate>

@property (nonatomic, strong) UILongPressGestureRecognizer *longRecognizer;
@property (nonatomic, strong) UITapGestureRecognizer *tapRecognizer;
@property (nonatomic, assign) CFIndex fisrtIndex;
@property (nonatomic, assign) CFIndex secondIndex;
@property (nonatomic, strong) E_MagnifiterView *magnifierView;
@property (nonatomic, copy) void (^longPressDoing)(CFRange range, EpubView *epubView);
@property (nonatomic, copy) void (^longPressDone)(CFRange range, EpubView *epubView);

@end

@implementation EpubView{

    NSRange selectedRange;//选择区域
    NSMutableArray *_allLinesFrameArr;
    NSMutableArray *_gestureLineFrameArr;
    NSArray *_badges;
    EpubPage *_activePage;//当前手势落在哪一页（左页或右页）

    UILabel *_bookNameLabel;
    UILabel *_chapterNameLabel;
    NSMutableArray *_btnArray;

}

- (BOOL)isSpreadLayout{
    return [EpubReadStyle sharedInstance].columnCount > 1;
}

/// 右页相对左页的横向偏移：一栏宽 + 栏距
- (CGFloat)spreadOffsetX{
    EpubReadStyle *readStyle = [EpubReadStyle sharedInstance];
    return readStyle.columnWidth + readStyle.columnGutter;
}

/// 把视图坐标里的点换算到某一页的坐标系：落在右边就取右页，x 减去一栏宽和栏距
- (EpubPage *)pageForPoint:(CGPoint)point localPoint:(CGPoint *)localPoint{
    EpubPage *page = _epubPage;
    CGPoint local = point;
    if (_rightPage) {
        EpubReadStyle *readStyle = [EpubReadStyle sharedInstance];
        CGFloat split = 16 + readStyle.columnWidth + readStyle.columnGutter / 2.0;
        if (point.x >= split) {
            page = _rightPage;
            local.x -= [self spreadOffsetX];
        }
    }
    if (localPoint) *localPoint = local;
    return page;
}

- (EpubPage *)activePage{
    return _activePage ?: _epubPage;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = YES;
        self.backgroundColor = [UIColor whiteColor];
        _allLinesFrameArr = [NSMutableArray array];
        _gestureLineFrameArr = [NSMutableArray array];
        _btnArray = [NSMutableArray array];
        [self addBookNameLabel:nil];
        [self addChapterNameLabel:nil];
        [self addGestures];
        _fisrtIndex = kCFNotFound;
    }
    return self;
}

- (void)addGestures{
    _longRecognizer = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(LongPressAction:)];
    _longRecognizer.enabled = YES;
    [self addGestureRecognizer:_longRecognizer];
    
    
    _tapRecognizer = [[UITapGestureRecognizer alloc] initWithTarget:nil action:nil];
    _tapRecognizer.enabled = YES;
    _tapRecognizer.delegate = self;
    [self addGestureRecognizer:_tapRecognizer];
}


- (E_MagnifiterView *)magnifierView {
    
    if (_magnifierView == nil) {
        _magnifierView = [[E_MagnifiterView alloc] init];
        //        if (_magnifiterImage == nil) {
        _magnifierView.backgroundColor = [UIColor whiteColor];
        //        }else{
        //            _magnifierView.backgroundColor = [UIColor colorWithPatternImage:_magnifiterImage];
        //        }
        _magnifierView.viewToMagnify = self;
        [self addSubview:_magnifierView];
    }
    return _magnifierView;
}

#pragma mark -移除放大镜
- (void)removeMaginfierView {
    
    if (_magnifierView) {
        [_magnifierView removeFromSuperview];
        _magnifierView = nil;
    }
}


#pragma mark - 长按手势
- (void)LongPressAction:(UILongPressGestureRecognizer *)longPress{
    
    if (longPress.state == UIGestureRecognizerStateBegan||longPress.state == UIGestureRecognizerStateChanged) {
        CGPoint point = [longPress locationInView:self];
        CGPoint localPoint = point;
        EpubPage *page = [self pageForPoint:point localPoint:&localPoint];
        _activePage = page;

        CFIndex index = ct_frameGetStringIndexForPosition(page.frameRef, localPoint, YES);
        
        if (index == kCFNotFound) {
            return;
        }
        
        self.magnifierView.touchPoint = point;
        if (_fisrtIndex == kCFNotFound) {
            _fisrtIndex = index;
            _secondIndex = index;
        }else{
            _secondIndex = index;
        }
        
        CFIndex index1 = _fisrtIndex;
        CFIndex index2 = _secondIndex;
        index1 = MIN(_fisrtIndex, _secondIndex);
        index2 = MAX(_fisrtIndex, _secondIndex);
        CFRange selectRange = CFRangeMake(index1, index2-index1+1);
        
        if (_longPressDoing) {
            _longPressDoing(selectRange,self);
        }
        
        [self drawBottomLineWithRange:selectRange];
        
        
    }else
        if (longPress.state == UIGestureRecognizerStateEnded) {
            
            [self removeMaginfierView];
            if (_fisrtIndex == -1) {
                return;
            }
            //存储选中的部分
            CFIndex index1 = _fisrtIndex;
            CFIndex index2 = _secondIndex;
            index1 = MIN(_fisrtIndex, _secondIndex);
            index2 = MAX(_fisrtIndex, _secondIndex);
            CFRange selectRange = CFRangeMake(index1, index2-index1+1);
            
            //            [EpubViewModel setSelectedRangeWithRange:selectRange selectedRanges:_selectedRanges epubPage:_pageModel epubBookModel:_bookModel];
            //            [self renderEpubView];
            _fisrtIndex = -1;
            _secondIndex = -1;
            
            if (_longPressDone) {
                _longPressDone(selectRange,self);
            }
        }
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer{
    if (gestureRecognizer == _tapRecognizer) {
        CGPoint point = [gestureRecognizer locationInView:self];
        CGPoint localPoint = point;
        EpubPage *page = [self pageForPoint:point localPoint:&localPoint];
        _activePage = page;
        //1.拿到点击区域，判断CFIndex，若是是选中的文字区域，返回NO，显示想法
        CFIndex index = ct_frameGetStringIndexForPosition(page.frameRef, localPoint, NO);
        if (_singleClick) {
            return _singleClick(index, self);
        }
        return YES;
    }
    return YES;
}

- (void)longPressDoing:(void (^)(CFRange range, EpubView *epubView))doing done:(void (^)(CFRange range, EpubView *epubView))done{
    _longPressDoing = doing;
    _longPressDone = done;
}

- (void)setEpubPage:(EpubPage *)epubPage{
    _epubPage = epubPage;
    if (_activePage == nil || _activePage == epubPage) {
        _activePage = epubPage;
    }
    _bookNameLabel.text = _epubPage.epubContent.epubChapter.epubCatalog.bookName;
    _chapterNameLabel.text = _epubPage.epubContent.epubChapter.title;
}

- (void)setRightPage:(EpubPage *)rightPage{
    _rightPage = rightPage;
    [self setNeedsDisplay];
}

- (void)addBookNameLabel:(NSSet *)objects{
    CGFloat w = (self.bounds.size.width-32)/2.0;
    UILabel *bookNameLabel = [[UILabel alloc]initWithFrame:CGRectMake(16, 10, w, 14)];
    bookNameLabel.font = [UIFont systemFontOfSize:13];
    bookNameLabel.textColor = [UIColor grayColor];
    [self addSubview:bookNameLabel];
    _bookNameLabel = bookNameLabel;
}

- (void)addChapterNameLabel:(NSSet *)objects{
    CGFloat w = (self.bounds.size.width-32)/2.0;
    UILabel *chapterNameLabel = [[UILabel alloc]initWithFrame:CGRectMake(16 + w, 10, w, 14)];
    chapterNameLabel.font = [UIFont systemFontOfSize:13];
    chapterNameLabel.textAlignment = NSTextAlignmentRight;
    chapterNameLabel.textColor = [UIColor grayColor];
    [self addSubview:chapterNameLabel];
    _chapterNameLabel = chapterNameLabel;
}

- (void)layoutSubviews{
    [super layoutSubviews];
    // 书页标签跟着视图宽度走，旋转、展开折叠屏之后也要对齐
    CGFloat w = (self.bounds.size.width-32)/2.0;
    _bookNameLabel.frame = CGRectMake(16, 10, w, 14);
    _chapterNameLabel.frame = CGRectMake(16 + w, 10, w, 14);
}

-(void)drawRect:(CGRect)rect
{
//    CGRect frame = ctline
    CGContextRef context = UIGraphicsGetCurrentContext();

    // Flip the coordinate system
    CGContextSetTextMatrix(context, CGAffineTransformIdentity);
    CGContextTranslateCTM(context, 0, self.bounds.size.height);
    CGContextScaleCTM(context, 1.0, -1.0);

    // 左页
    [self drawPage:_epubPage inContext:context offsetX:0];
    // 右页：坐标和左页一样，整体右移一栏宽加栏距
    if (_rightPage) {
        [self drawPage:_rightPage inContext:context offsetX:[self spreadOffsetX]];
    }

    CGContextSetFillColorWithColor(context, [EpubReadStyle sharedInstance].bottomLineColor.CGColor);

    for (NSValue *rectValue in _allLinesFrameArr) {
        CGRect rect = [rectValue CGRectValue];
        rect.origin.y -= 2.5;
        rect.size.height = 1.5;
        rect.size.width -= 1.5;
        CGContextFillRect(context, rect);
    }

    for (NSValue *rectValue in _gestureLineFrameArr) {
        CGRect rect = [rectValue CGRectValue];
        rect.origin.y -= 2.5;
        rect.size.height = 1.5;
        rect.size.width -= 1.5;
        CGContextFillRect(context, rect);
    }
    [self addBadgeButtonsWithBadges:_badges];
}

/// 某一页在视图里的横向偏移：右页右移一栏
- (CGFloat)offsetXForPage:(EpubPage *)page{
    if (page && page == _rightPage) {
        return [self spreadOffsetX];
    }
    return 0;
}

/// 画一页的正文和图片。context 已经翻成 y 向上的坐标系
- (void)drawPage:(EpubPage *)page inContext:(CGContextRef)context offsetX:(CGFloat)offsetX{
    if (page == nil) {
        return;
    }
    CGContextSaveGState(context);
    if (offsetX != 0) {
        CGContextTranslateCTM(context, offsetX, 0);
    }

    if (page.frameRef) {
        CTFrameDraw((CTFrameRef)page.frameRef, context);
    }

    for (EpubImageInfo* imageInfo in page.images) {
        @autoreleasepool {
            UIImage *img = [UIImage imageWithContentsOfFile:imageInfo.filePath];
            if (img.CGImage == NULL) continue;
            // 上下文已经翻成 CoreText 的 y 向上坐标系，这里直接按 y 向上画：
            // imgFrame 的 origin.y 是视图里的上边缘，换到 y 向上就是底边 = 视图高度 - 上边缘 - 高度
            CGRect imgBounds = imageInfo.imgFrame;
            CGRect drawRect = CGRectMake(CGRectGetMinX(imgBounds),
                                         self.bounds.size.height - CGRectGetMaxY(imgBounds),
                                         imgBounds.size.width,
                                         imgBounds.size.height);
            CGContextDrawImage(context, drawRect, img.CGImage);
        }
    }

    CGContextRestoreGState(context);
}

- (void)drawBottomLineWithRange:(CFRange)range{
    //后台只负责计算，结果回到主线程再赋值，避免和 drawRect 同时读写数组
    EpubPage *epubPage = [self activePage];
    CGFloat offsetX = [self offsetXForPage:epubPage];
    dispatch_async(drawline_serial_queue(), ^{
        NSArray *lineFrames = [self lineFramesForRange:range page:epubPage offsetX:offsetX];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self->_gestureLineFrameArr removeAllObjects];
            if (lineFrames) {
                [self->_gestureLineFrameArr addObjectsFromArray:lineFrames];
            }
            [self setNeedsDisplay];
        });
    });
}

/// 画下划线用的行矩形。右页的矩形整体右移一栏，画的时候就不用再区分左右页
- (NSArray *)lineFramesForRange:(CFRange)range page:(EpubPage *)page offsetX:(CGFloat)offsetX{
    NSArray *frames = ct_frameGetFrameOfStringInRange(page.frameRef, range);
    if (offsetX == 0 || frames.count == 0) {
        return frames;
    }
    NSMutableArray *shifted = [NSMutableArray arrayWithCapacity:frames.count];
    for (NSValue *value in frames) {
        [shifted addObject:[NSValue valueWithCGRect:CGRectOffset([value CGRectValue], offsetX, 0)]];
    }
    return shifted;
}

/// 某个范围落在哪一页上
- (EpubPage *)pageContainingRange:(CFRange)range{
    NSRange r = NSMakeRange(range.location, range.length);
    if (_rightPage && NSRangeContainsLocation(_rightPage.range, r.location)) {
        return _rightPage;
    }
    if (_epubPage && NSRangeContainsLocation(_epubPage.range, r.location)) {
        return _epubPage;
    }
    return [self activePage];
}

- (void)addBadgeButtonsWithBadges:(NSArray *)badges{
    
    for (UIButton *badgeBtn in _btnArray) {
        [badgeBtn removeFromSuperview];
    }
    [_btnArray removeAllObjects];
    
    for (EpubBadgeModel *badge in badges) {
        EpubBadgeBtn *badgeBtn = [[EpubBadgeBtn alloc]initWithFrame:CGRectMake(0, 0, 30, 30)];
        badgeBtn.badgeModel = badge;
        badgeBtn.center = badge.center;
//        badgeBtn.backColor = [EpubMindView mindView].lineColor;
        [badgeBtn setTitle:[NSString stringWithFormat:@"%ld",badge.num] forState:UIControlStateNormal];
        [badgeBtn addTarget:self action:@selector(mindBtn_Click:) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:badgeBtn];
        [_btnArray addObject:badgeBtn];
    }
}

- (void)mindBtn_Click:(EpubBadgeBtn *)btn{
    [[NSNotificationCenter defaultCenter] postNotificationName:EpubBadgeButtonClickedNotification object:btn.badgeModel.mindModels];
}

- (void)drawAllLinesWithSelectRanges:(NSArray *)selectRanges badges:(NSArray *)badges{

    //后台只负责计算，结果回到主线程再赋值，避免和 drawRect 同时读写数组
    dispatch_async(drawline_serial_queue(), ^{
        NSMutableArray *lineFrames = [NSMutableArray array];
        for (NSValue *rangeValue in selectRanges) {
            CFRange range = NSRangeTransferToCFRange([rangeValue rangeValue]);
            EpubPage *page = [self pageContainingRange:range];
            NSArray *linesOfRange = [self lineFramesForRange:range page:page offsetX:[self offsetXForPage:page]];
            if (linesOfRange) {
                [lineFrames addObjectsFromArray:linesOfRange];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_badges = badges;
            [self->_allLinesFrameArr removeAllObjects];
            [self->_allLinesFrameArr addObjectsFromArray:lineFrames];
            [self->_gestureLineFrameArr removeAllObjects];
            [self setNeedsDisplay];
        });
    });
}

@end
