#import "MZOverlay.h"
#import "MZMacro.h"
#import "MZMemory.h"
#import "MZTouch.h"
#import "MZLog.h"

static UIWindow *gOverlayWindow = nil;

UIWindow *MZOverlayWindowIfCreated(void)
{
    return gOverlayWindow;
}

@interface MZPassThroughView : UIView
@end

@implementation MZPassThroughView

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    UIView *v = [super hitTest:point withEvent:event];
    return (v == self) ? nil : v;
}

@end

/// Overlay window that lets touches fall through to the game window when they
/// do not hit our own controls. Without this override the window itself becomes
/// the hit-test result and swallows every touch ("screen locked").
@interface MZOverlayWindow : UIWindow
@end

@implementation MZOverlayWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    UIView *v = [super hitTest:point withEvent:event];
    if (v == self) return nil;
    return v;
}

@end

@interface MZOverlayController : UIViewController <UITextFieldDelegate>

@property (nonatomic, strong) UIButton *fab;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UIScrollView *scroll;
@property (nonatomic, strong) UIStackView *stack;
@property (nonatomic, strong) NSLayoutConstraint *panelWidth;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIButton *recBtn;
@property (nonatomic, strong) UIButton *playBtn;
@property (nonatomic, strong) UIButton *stopBtn;
@property (nonatomic, strong) UIButton *clearBtn;
@property (nonatomic, strong) UITextField *intervalField;
@property (nonatomic, strong) UISwitch *loopSwitch;
@property (nonatomic, strong) UISwitch *jitterSwitch;
@property (nonatomic, strong) UITextView *macroView;
@property (nonatomic, strong) UITextField *memValueField;
@property (nonatomic, strong) UISegmentedControl *typeSegment;
@property (nonatomic, strong) UIButton *searchBtn;
@property (nonatomic, strong) UIButton *refineBtn;
@property (nonatomic, strong) UIButton *memResetBtn;
@property (nonatomic, strong) UILabel *memCountLabel;
@property (nonatomic, strong) UITextView *memResultsView;
@property (nonatomic, strong) UITextField *idxField;
@property (nonatomic, strong) UITextField *writeValueField;
@property (nonatomic, strong) UIButton *writeBtn;
@property (nonatomic, strong) UIButton *freezeBtn;
@property (nonatomic, strong) UIButton *unfreezeBtn;
@property (nonatomic, strong) UITextField *minField;
@property (nonatomic, strong) UITextField *maxField;
@property (nonatomic, strong) UITextView *savedView;
@property (nonatomic, strong) UITextField *savedAddrField;
@property (nonatomic, strong) UITextField *savedNameField;
@property (nonatomic, strong) UITextField *savedIdxField;
@property (nonatomic, strong) UITextView *logView;
@property (nonatomic, strong) MZMemoryScanner *scanner;

@end

@implementation MZOverlayController {
    UIToolbar *_kbToolbar;
    BOOL _fabPlaced;
    BOOL _scanning;
}

#pragma mark - Lifecycle

- (void)loadView
{
    MZPassThroughView *v = [[MZPassThroughView alloc] initWithFrame:UIScreen.mainScreen.bounds];
    v.backgroundColor = UIColor.clearColor;
    self.view = v;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.scanner = [MZMemoryScanner new];
    [self buildUI];
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(onMacroChanged) name:MZMacroDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(onLogChanged) name:MZLogDidChangeNotification object:nil];
    [self refreshAll];
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations
{
    return UIInterfaceOrientationMaskAll;
}

- (BOOL)shouldAutorotate
{
    return YES;
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    UIEdgeInsets insets = self.view.safeAreaInsets;
    if (!_fabPlaced) {
        _fabPlaced = YES;
        self.fab.frame = CGRectMake(insets.left + 8, insets.top + 8, 44, 44);
    }
    CGFloat maxW = self.view.bounds.size.width - insets.left - insets.right - 16.0;
    if (maxW > 100.0) self.panelWidth.constant = MIN(350.0, maxW);
    [self clampFab];
}

- (void)clampFab
{
    if (!self.fab) return;
    UIEdgeInsets insets = self.view.safeAreaInsets;
    CGSize size = self.view.bounds.size;
    CGFloat half = 22.0;
    CGFloat x = MIN(MAX(self.fab.center.x, insets.left + half), size.width - insets.right - half);
    CGFloat y = MIN(MAX(self.fab.center.y, insets.top + half), size.height - insets.bottom - half);
    self.fab.center = CGPointMake(x, y);
}

#pragma mark - UI helpers

- (UILabel *)sectionLabel:(NSString *)text
{
    UILabel *l = [UILabel new];
    l.text = text;
    l.font = [UIFont systemFontOfSize:10 weight:UIFontWeightBold];
    l.textColor = [UIColor colorWithWhite:1 alpha:0.55];
    l.numberOfLines = 0;
    return l;
}

- (UIButton *)buttonWithTitle:(NSString *)title action:(SEL)action
{
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    b.titleLabel.adjustsFontSizeToFitWidth = YES;
    b.titleLabel.minimumScaleFactor = 0.65;
    b.backgroundColor = [UIColor colorWithWhite:1 alpha:0.16];
    b.layer.cornerRadius = 7;
    b.clipsToBounds = YES;
    [b.heightAnchor constraintEqualToConstant:32].active = YES;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (UITextField *)fieldWithPlaceholder:(NSString *)placeholder
{
    UITextField *f = [UITextField new];
    f.placeholder = placeholder;
    f.borderStyle = UITextBorderStyleNone;
    f.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    f.textColor = UIColor.whiteColor;
    f.font = [UIFont systemFontOfSize:12];
    f.textAlignment = NSTextAlignmentCenter;
    f.autocorrectionType = UITextAutocorrectionTypeNo;
    f.autocapitalizationType = UITextAutocapitalizationTypeNone;
    f.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    f.returnKeyType = UIReturnKeyDone;
    f.delegate = self;
    f.layer.cornerRadius = 6;
    f.clipsToBounds = YES;
    f.inputAccessoryView = _kbToolbar;
    [f.heightAnchor constraintEqualToConstant:32].active = YES;
    return f;
}

- (UITextView *)textViewWithHeight:(CGFloat)height
{
    UITextView *tv = [UITextView new];
    tv.editable = NO;
    tv.selectable = YES;
    tv.scrollEnabled = YES;
    tv.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
    tv.textColor = [UIColor colorWithWhite:1 alpha:0.92];
    tv.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    tv.layer.cornerRadius = 6;
    tv.clipsToBounds = YES;
    tv.textContainerInset = UIEdgeInsetsMake(5, 5, 5, 5);
    [tv.heightAnchor constraintEqualToConstant:height].active = YES;
    return tv;
}

- (UIStackView *)row:(NSArray<UIView *> *)views equal:(BOOL)equal
{
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:views];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 6;
    row.alignment = UIStackViewAlignmentFill;
    row.distribution = equal ? UIStackViewDistributionFillEqually : UIStackViewDistributionFill;
    return row;
}

#pragma mark - Build UI

- (void)buildUI
{
    UIView *root = self.view;

    _kbToolbar = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
    _kbToolbar.barStyle = UIBarStyleBlack;
    _kbToolbar.tintColor = UIColor.whiteColor;
    UIBarButtonItem *flex = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace
                                                                           target:nil action:nil];
    UIBarButtonItem *done = [[UIBarButtonItem alloc] initWithTitle:@"Готово" style:UIBarButtonItemStyleDone
                                                             target:self action:@selector(onDoneKeyboard)];
    _kbToolbar.items = @[flex, done];

    UIButton *fab = [UIButton buttonWithType:UIButtonTypeCustom];
    fab.frame = CGRectMake(8, 8, 44, 44);
    [fab setTitle:@"MZ" forState:UIControlStateNormal];
    [fab setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    fab.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    fab.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.78];
    fab.layer.cornerRadius = 22;
    fab.layer.borderWidth = 1.0;
    fab.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.4].CGColor;
    [fab addTarget:self action:@selector(onTogglePanel) forControlEvents:UIControlEventTouchUpInside];
    [fab addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onDragFab:)]];
    [root addSubview:fab];
    self.fab = fab;

    UIView *panel = [UIView new];
    panel.translatesAutoresizingMaskIntoConstraints = NO;
    panel.backgroundColor = [UIColor colorWithWhite:0.06 alpha:0.95];
    panel.layer.cornerRadius = 14;
    panel.clipsToBounds = YES;
    panel.hidden = YES;
    [root addSubview:panel];
    self.panel = panel;

    self.panelWidth = [panel.widthAnchor constraintEqualToConstant:350];
    UILayoutGuide *safe = root.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        self.panelWidth,
        [panel.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:8],
        [panel.topAnchor constraintEqualToAnchor:safe.topAnchor constant:56],
        [panel.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-8],
    ]];

    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = YES;
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [panel addSubview:scroll];
    self.scroll = scroll;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:panel.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor],
    ]];

    UIStackView *stack = [UIStackView new];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    stack.alignment = UIStackViewAlignmentFill;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];
    self.stack = stack;
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:10],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:10],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-10],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-10],
    ]];

    // Header
    UILabel *title = [UILabel new];
    title.text = @"Matreshka Mod 2.0";
    title.font = [UIFont boldSystemFontOfSize:15];
    title.textColor = UIColor.whiteColor;
    UIButton *close = [self buttonWithTitle:@"×" action:@selector(onTogglePanel)];
    [close.widthAnchor constraintEqualToConstant:34].active = YES;
    [stack addArrangedSubview:[self row:@[title, close] equal:NO]];

    UILabel *status = [UILabel new];
    status.font = [UIFont systemFontOfSize:10];
    status.numberOfLines = 0;
    status.textColor = [UIColor colorWithWhite:1 alpha:0.75];
    [stack addArrangedSubview:status];
    self.statusLabel = status;

    // Macro section
    [stack addArrangedSubview:[self sectionLabel:@"АВТОКЛИКЕР / МАКРОС"]];

    self.recBtn = [self buttonWithTitle:@"● Записать" action:@selector(onRecord)];
    self.playBtn = [self buttonWithTitle:@"▶ Играть" action:@selector(onPlay)];
    self.stopBtn = [self buttonWithTitle:@"■ Стоп" action:@selector(onStop)];
    [stack addArrangedSubview:[self row:@[self.recBtn, self.playBtn, self.stopBtn] equal:YES]];

    UILabel *intLabel = [UILabel new];
    intLabel.text = @"Интервал, с";
    intLabel.font = [UIFont systemFontOfSize:11];
    intLabel.textColor = [UIColor colorWithWhite:1 alpha:0.8];

    self.intervalField = [self fieldWithPlaceholder:@"0.30"];
    [self.intervalField.widthAnchor constraintEqualToConstant:64].active = YES;
    [self.intervalField addTarget:self action:@selector(onIntervalEditing:) forControlEvents:UIControlEventEditingChanged];

    UILabel *loopLabel = [UILabel new];
    loopLabel.text = @"Цикл";
    loopLabel.font = [UIFont systemFontOfSize:11];
    loopLabel.textColor = [UIColor colorWithWhite:1 alpha:0.8];

    self.loopSwitch = [UISwitch new];
    [self.loopSwitch addTarget:self action:@selector(onLoopChanged) forControlEvents:UIControlEventValueChanged];
    [stack addArrangedSubview:[self row:@[intLabel, self.intervalField] equal:NO]];

    UILabel *jitLabel = [UILabel new];
    jitLabel.text = @"Джиттер";
    jitLabel.font = [UIFont systemFontOfSize:11];
    jitLabel.textColor = [UIColor colorWithWhite:1 alpha:0.8];
    self.jitterSwitch = [UISwitch new];
    [self.jitterSwitch addTarget:self action:@selector(onJitterChanged) forControlEvents:UIControlEventValueChanged];
    [stack addArrangedSubview:[self row:@[loopLabel, self.loopSwitch, jitLabel, self.jitterSwitch] equal:NO]];

    self.macroView = [self textViewWithHeight:64];
    [stack addArrangedSubview:self.macroView];

    self.clearBtn = [self buttonWithTitle:@"Очистить точки" action:@selector(onClearMacro)];
    [stack addArrangedSubview:self.clearBtn];

    // Memory section
    [stack addArrangedSubview:[self sectionLabel:@"ПАМЯТЬ: ПОИСК И ПРАВКА"]];

    self.memValueField = [self fieldWithPlaceholder:@"Значение"];
    self.typeSegment = [[UISegmentedControl alloc] initWithItems:@[@"I32", @"F32", @"I64", @"F64"]];
    self.typeSegment.selectedSegmentIndex = 0;
    self.typeSegment.apportionsSegmentWidthsByContent = YES;
    self.typeSegment.selectedSegmentTintColor = [UIColor colorWithWhite:1 alpha:0.32];
    UIFont *segFont = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    [self.typeSegment setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:1 alpha:0.8],
                                               NSFontAttributeName: segFont}
                                    forState:UIControlStateNormal];
    [self.typeSegment setTitleTextAttributes:@{NSForegroundColorAttributeName: UIColor.whiteColor,
                                               NSFontAttributeName: segFont}
                                    forState:UIControlStateSelected];
    [self.typeSegment.heightAnchor constraintEqualToConstant:32].active = YES;
    [stack addArrangedSubview:[self row:@[self.memValueField, self.typeSegment] equal:NO]];

    self.searchBtn = [self buttonWithTitle:@"Поиск" action:@selector(onSearch)];
    self.refineBtn = [self buttonWithTitle:@"Уточнить" action:@selector(onRefine)];
    self.memResetBtn = [self buttonWithTitle:@"Сброс" action:@selector(onMemReset)];
    [stack addArrangedSubview:[self row:@[self.searchBtn, self.refineBtn, self.memResetBtn] equal:YES]];

    UILabel *countLabel = [UILabel new];
    countLabel.font = [UIFont systemFontOfSize:10];
    countLabel.textColor = [UIColor colorWithWhite:1 alpha:0.7];
    countLabel.numberOfLines = 0;
    [stack addArrangedSubview:countLabel];
    self.memCountLabel = countLabel;

    self.memResultsView = [self textViewWithHeight:120];
    [stack addArrangedSubview:self.memResultsView];

    self.idxField = [self fieldWithPlaceholder:@"№"];
    [self.idxField.widthAnchor constraintEqualToConstant:52].active = YES;
    self.writeValueField = [self fieldWithPlaceholder:@"Новое значение"];
    self.writeBtn = [self buttonWithTitle:@"Записать" action:@selector(onWrite)];
    [stack addArrangedSubview:[self row:@[self.idxField, self.writeValueField, self.writeBtn] equal:NO]];

    self.freezeBtn = [self buttonWithTitle:@"❄ Заморозить" action:@selector(onFreeze)];
    self.unfreezeBtn = [self buttonWithTitle:@"Разморозить всё" action:@selector(onUnfreezeAll)];
    [stack addArrangedSubview:[self row:@[self.freezeBtn, self.unfreezeBtn] equal:YES]];

    // Unknown value search
    self.minField = [self fieldWithPlaceholder:@"Мин (пусто = -∞)"];
    self.maxField = [self fieldWithPlaceholder:@"Макс (пусто = +∞)"];
    [stack addArrangedSubview:[self row:@[self.minField, self.maxField] equal:YES]];

    [stack addArrangedSubview:[self row:@[[self buttonWithTitle:@"Снимок" action:@selector(onSnapshot)],
                                            [self buttonWithTitle:@"Изменилось" action:@selector(onFilterChanged)],
                                            [self buttonWithTitle:@"Увелич." action:@selector(onFilterIncreased)]] equal:YES]];
    [stack addArrangedSubview:[self row:@[[self buttonWithTitle:@"Уменьш." action:@selector(onFilterDecreased)],
                                            [self buttonWithTitle:@"Не изм." action:@selector(onFilterUnchanged)],
                                            [self buttonWithTitle:@"Равно" action:@selector(onFilterEqual)]] equal:YES]];
    [stack addArrangedSubview:[self row:@[[self buttonWithTitle:@"Записать всем" action:@selector(onWriteAll)],
                                            [self buttonWithTitle:@"❄ Заморозить все" action:@selector(onFreezeAll)]] equal:YES]];

    // Saved addresses
    [stack addArrangedSubview:[self sectionLabel:@"СОХРАНЁННЫЕ АДРЕСА (I32/default тип сверху)"]];
    self.savedAddrField = [self fieldWithPlaceholder:@"0x… / N+0x… / M+0x…"];
    self.savedNameField = [self fieldWithPlaceholder:@"Имя"];
    [self.savedNameField.widthAnchor constraintEqualToConstant:72].active = YES;
    [stack addArrangedSubview:[self row:@[self.savedAddrField, self.savedNameField,
                                            [self buttonWithTitle:@"＋" action:@selector(onAddSaved)]] equal:NO]];
    self.savedView = [self textViewWithHeight:70];
    [stack addArrangedSubview:self.savedView];
    self.savedIdxField = [self fieldWithPlaceholder:@"№"];
    [self.savedIdxField.widthAnchor constraintEqualToConstant:44].active = YES;
    [stack addArrangedSubview:[self row:@[self.savedIdxField,
                                            [self buttonWithTitle:@"Записать" action:@selector(onSavedWrite)],
                                            [self buttonWithTitle:@"❄" action:@selector(onSavedFreeze)],
                                            [self buttonWithTitle:@"✕" action:@selector(onSavedDelete)]] equal:YES]];

    // Game section
    [stack addArrangedSubview:[self sectionLabel:@"ИГРА"]];

    // Log
    [stack addArrangedSubview:[self sectionLabel:@"ЛОГ"]];
    [stack addArrangedSubview:[self row:@[[self buttonWithTitle:@"Диагностика iOS" action:@selector(onDiag)],
                                            [self buttonWithTitle:@"Диагностика игры" action:@selector(onGameDiag)]] equal:YES]];
    [stack addArrangedSubview:[self buttonWithTitle:@"Сброс файлов игры (перекачает заново)" action:@selector(onResetGameFiles)]];
    self.logView = [self textViewWithHeight:70];
    [stack addArrangedSubview:self.logView];
}

#pragma mark - Refresh

- (void)refreshAll
{
    [self refreshStatus];
    [self refreshMacro];
    [self refreshMemory];
    [self refreshLog];
}

- (void)refreshStatus
{
    BOOL ok = [MZTouchEngine isAvailable];
    if (ok) {
        self.statusLabel.text = @"Тач-движок: OK";
        self.statusLabel.textColor = [UIColor colorWithRed:0.45 green:0.9 blue:0.45 alpha:1.0];
    } else {
        self.statusLabel.text = [NSString stringWithFormat:@"Тач-движок: НЕТ (%@)", [MZTouchEngine diagnostics]];
        self.statusLabel.textColor = [UIColor colorWithRed:1.0 green:0.45 blue:0.45 alpha:1.0];
    }
}

- (void)refreshMacro
{
    MZMacroEngine *m = MZMacroEngine.shared;
    [self.recBtn setTitle:(m.recording ? @"■ Стоп записи" : @"● Записать") forState:UIControlStateNormal];
    [self.playBtn setTitle:(m.playing ? @"⏸ Пауза" : @"▶ Играть") forState:UIControlStateNormal];
    self.recBtn.backgroundColor = m.recording ? [UIColor colorWithRed:0.62 green:0.14 blue:0.14 alpha:0.95]
                                              : [UIColor colorWithWhite:1 alpha:0.16];
    self.playBtn.backgroundColor = m.playing ? [UIColor colorWithRed:0.14 green:0.45 blue:0.22 alpha:0.95]
                                             : [UIColor colorWithWhite:1 alpha:0.16];
    self.macroView.text = [m pointsSummary];
    if (!self.intervalField.isFirstResponder) {
        self.intervalField.text = [NSString stringWithFormat:@"%.2f", m.interval];
    }
    self.loopSwitch.on = m.loop;
    self.jitterSwitch.on = m.jitter;
}

- (void)refreshMemory
{
    self.memCountLabel.text = [NSString stringWithFormat:@"Найдено: %lu • Сохранено: %lu • Заморожено: %lu",
                               (unsigned long)self.scanner.resultCount, (unsigned long)self.scanner.savedCount,
                               (unsigned long)self.scanner.frozenCount];
    NSArray<NSString *> *lines = [self.scanner resultLinesWithLimit:150];
    self.memResultsView.text = lines.count ? [lines componentsJoinedByString:@"\n"] : @"—";
    NSArray<NSString *> *slines = [self.scanner savedLinesWithLimit:50];
    self.savedView.text = slines.count ? [slines componentsJoinedByString:@"\n"] : @"—";
}

- (void)refreshLog
{
    self.logView.text = MZLogRecentText();
    if (self.logView.text.length > 0) {
        [self.logView scrollRangeToVisible:NSMakeRange(self.logView.text.length, 0)];
    }
}

- (void)onMacroChanged { [self refreshMacro]; }
- (void)onLogChanged { [self refreshLog]; }

#pragma mark - Actions: overlay

- (void)onTogglePanel
{
    [self.view endEditing:YES];
    self.panel.hidden = !self.panel.hidden;
    if (!self.panel.hidden) [self refreshAll];
}

- (void)onDragFab:(UIPanGestureRecognizer *)g
{
    CGPoint t = [g translationInView:self.view];
    self.fab.center = CGPointMake(self.fab.center.x + t.x, self.fab.center.y + t.y);
    [g setTranslation:CGPointMake(0, 0) inView:self.view];
    [self clampFab];
}

- (void)onDoneKeyboard
{
    [self.view endEditing:YES];
}

#pragma mark - Actions: macro

- (void)onRecord
{
    MZMacroEngine *m = MZMacroEngine.shared;
    if (m.recording) {
        [m stopRecording];
    } else {
        [m stopPlayback];
        [m startRecording];
    }
    [self refreshMacro];
}

- (void)onPlay
{
    MZMacroEngine *m = MZMacroEngine.shared;
    if (m.playing) {
        [m stopPlayback];
    } else {
        [m stopRecording];
        [m startPlayback];
    }
    [self refreshMacro];
}

- (void)onStop
{
    MZMacroEngine *m = MZMacroEngine.shared;
    [m stopRecording];
    [m stopPlayback];
    [self refreshMacro];
}

- (void)onClearMacro
{
    [MZMacroEngine.shared clearPoints];
    [self refreshMacro];
}

- (void)onIntervalEditing:(UITextField *)field
{
    double v = [field.text doubleValue];
    if (v > 0.0) MZMacroEngine.shared.interval = v;
}

- (void)onLoopChanged
{
    MZMacroEngine.shared.loop = self.loopSwitch.on;
}

- (void)onJitterChanged
{
    MZMacroEngine.shared.jitter = self.jitterSwitch.on;
}

- (void)onDiag
{
    MZLog(@"diagnostics: %@", [MZTouchEngine diagnostics]);
    MZLog(@"%@", [MZTouchEngine selectorDump]);
    [self refreshLog];
}

#pragma mark - Actions: memory

- (void)onSearch
{
    [self.view endEditing:YES];
    if (_scanning) return;
    _scanning = YES;
    NSString *txt = [self.memValueField.text copy];
    MZValueType t = (MZValueType)self.typeSegment.selectedSegmentIndex;
    MZMemoryScanner *sc = self.scanner;
    self.memCountLabel.text = @"Ищу…";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSUInteger n = [sc searchInitialText:txt type:t];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_scanning = NO;
            if (n == NSNotFound) MZLog(@"память: «%@» — не число для выбранного типа", txt);
            [self refreshMemory];
        });
    });
}

- (void)onRefine
{
    [self.view endEditing:YES];
    if (_scanning) return;
    if (self.scanner.resultCount == 0) {
        MZLog(@"память: нечего уточнять — сначала «Поиск»");
        return;
    }
    _scanning = YES;
    NSString *txt = [self.memValueField.text copy];
    MZMemoryScanner *sc = self.scanner;
    self.memCountLabel.text = @"Уточняю…";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSUInteger n = [sc refineWithText:txt];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_scanning = NO;
            if (n == NSNotFound) MZLog(@"память: «%@» — не число для выбранного типа", txt);
            [self refreshMemory];
        });
    });
}

- (void)onMemReset
{
    [self.scanner reset];
    MZLog(@"память: список сброшен");
    [self refreshMemory];
}

- (void)onWrite
{
    NSInteger idx = [self.idxField.text integerValue];
    BOOL ok = [self.scanner writeText:self.writeValueField.text toIndex:idx];
    MZLog(@"память: запись №%ld → %@", (long)idx, ok ? @"ok" : @"ошибка");
    [self refreshMemory];
}

- (void)onFreeze
{
    NSInteger idx = [self.idxField.text integerValue];
    NSString *txt = [self.writeValueField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    BOOL ok = [self.scanner setFrozenAtIndex:idx text:(txt.length ? txt : nil) enabled:YES];
    MZLog(@"память: заморозка №%ld → %@", (long)idx, ok ? @"ok" : @"ошибка");
    [self refreshMemory];
}

- (void)onUnfreezeAll
{
    [self.scanner unfreezeAll];
    MZLog(@"память: заморозка снята");
    [self refreshMemory];
}

#pragma mark - Actions: unknown value / batch

- (void)runSnapshot
{
    if (_scanning) return;
    _scanning = YES;
    NSString *mn = [self.minField.text copy] ?: @"";
    NSString *mx = [self.maxField.text copy] ?: @"";
    MZValueType t = (MZValueType)self.typeSegment.selectedSegmentIndex;
    MZMemoryScanner *sc = self.scanner;
    self.memCountLabel.text = @"Снимок…";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSUInteger n = [sc snapshotMinText:mn maxText:mx type:t];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_scanning = NO;
            if (n == NSNotFound) MZLog(@"память: снимок — неверный диапазон/значение");
            [self refreshMemory];
        });
    });
}

- (void)runFilter:(MZDiffMode)mode
{
    if (_scanning) return;
    if (self.scanner.resultCount == 0 && self.scanner.savedCount == 0) {
        MZLog(@"память: сначала «Поиск» или «Снимок»");
        return;
    }
    _scanning = YES;
    NSString *txt = [self.memValueField.text copy] ?: @"";
    MZMemoryScanner *sc = self.scanner;
    self.memCountLabel.text = @"Фильтр…";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSUInteger n = [sc filterSnapshotMode:mode text:txt];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_scanning = NO;
            if (n == NSNotFound) MZLog(@"память: «%@» — не число для выбранного типа", txt);
            [self refreshMemory];
        });
    });
}

- (void)onSnapshot { [self runSnapshot]; }
- (void)onFilterChanged { [self runFilter:MZDiffModeChanged]; }
- (void)onFilterUnchanged { [self runFilter:MZDiffModeUnchanged]; }
- (void)onFilterIncreased { [self runFilter:MZDiffModeIncreased]; }
- (void)onFilterDecreased { [self runFilter:MZDiffModeDecreased]; }
- (void)onFilterEqual { [self runFilter:MZDiffModeEqual]; }

- (void)onWriteAll
{
    [self.view endEditing:YES];
    NSUInteger n = [self.scanner writeTextToAll:self.writeValueField.text];
    MZLog(@"память: записано всем — %lu", (unsigned long)n);
    [self refreshMemory];
}

- (void)onFreezeAll
{
    [self.view endEditing:YES];
    NSUInteger n = [self.scanner freezeAllWithText:self.writeValueField.text];
    MZLog(@"память: заморожено — %lu", (unsigned long)n);
    [self refreshMemory];
}

#pragma mark - Actions: saved addresses

- (void)onAddSaved
{
    [self.view endEditing:YES];
    NSString *spec = self.savedAddrField.text;
    NSString *name = self.savedNameField.text;
    MZValueType t = (MZValueType)self.typeSegment.selectedSegmentIndex;
    BOOL ok = [self.scanner addSavedSpec:spec name:name type:t];
    if (!ok) MZLog(@"память: адрес «%@» не разобран (0x…/N+0x…/M+0x…)", spec);
    self.savedAddrField.text = @"";
    [self refreshMemory];
}

- (void)onSavedWrite
{
    [self.view endEditing:YES];
    NSInteger idx = [self.savedIdxField.text integerValue];
    BOOL ok = [self.scanner writeText:self.writeValueField.text toSavedIndex:idx];
    MZLog(@"память: запись сохр. №%ld → %@", (long)idx, ok ? @"ok" : @"ошибка");
    [self refreshMemory];
}

- (void)onSavedFreeze
{
    [self.view endEditing:YES];
    NSInteger idx = [self.savedIdxField.text integerValue];
    NSString *txt = [self.writeValueField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    BOOL ok = [self.scanner freezeSavedIndex:idx text:(txt.length ? txt : nil) enabled:YES];
    MZLog(@"память: заморозка сохр. №%ld → %@", (long)idx, ok ? @"ok" : @"ошибка");
    [self refreshMemory];
}

- (void)onSavedDelete
{
    [self.view endEditing:YES];
    NSInteger idx = [self.savedIdxField.text integerValue];
    BOOL ok = [self.scanner removeSavedIndex:idx];
    MZLog(@"память: удалён сохр. №%ld → %@", (long)idx, ok ? @"ok" : @"ошибка");
    [self refreshMemory];
}

#pragma mark - Actions: game

- (void)onGameDiag
{
    [self.view endEditing:YES];
    NSArray *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *doc = docs.firstObject ?: @"";
    NSString *filesDir = [doc stringByAppendingPathComponent:@"files"];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSDictionary *attrs = [fm attributesOfFileSystemForPath:doc error:nil];
    unsigned long long freeB = [attrs[NSFileSystemFreeSize] unsignedLongLongValue];
    NSArray *items = [fm contentsOfDirectoryAtPath:filesDir error:nil];
    MZLog(@"игра: свободно %.2f ГБ; files: %@", (double)freeB / (1024.0 * 1024.0 * 1024.0),
          items.count ? [items componentsJoinedByString:@","] : @"НЕТ КАТАЛОГА");
    NSString *logPath = [filesDir stringByAppendingPathComponent:@"matreshka_log.txt"];
    NSData *d = [NSData dataWithContentsOfFile:logPath];
    if (d.length) {
        NSUInteger len = MIN(d.length, (NSUInteger)1800);
        NSData *tail = [d subdataWithRange:NSMakeRange(d.length - len, len)];
        NSString *s = [[NSString alloc] initWithData:tail encoding:NSUTF8StringEncoding];
        if (!s) s = [[NSString alloc] initWithData:tail encoding:NSISOLatin1StringEncoding];
        MZLog(@"лог игры:\n%@", s ?: @"?");
    } else {
        MZLog(@"лог игры не найден: %@", logPath);
    }
    [self refreshLog];
}

- (void)onResetGameFiles
{
    [self.view endEditing:YES];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Сброс файлов игры"
                                                             message:@"Удалить Documents/files и скачать ресурсы заново (~1.4 ГБ)? Нужно ≥3 ГБ свободного места."
                                                      preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) ws = self;
    [a addAction:[UIAlertAction actionWithTitle:@"Удалить" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *act) {
        NSArray *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        NSString *filesDir = [docs.firstObject stringByAppendingPathComponent:@"files"];
        NSError *err = nil;
        BOOL ok = [NSFileManager.defaultManager removeItemAtPath:filesDir error:&err];
        MZLog(@"сброс файлов: %@ (%@)", ok ? @"удалено" : @"ошибка", err.localizedDescription ?: filesDir);
        [ws refreshLog];
    }]];
    [self presentViewController:a animated:YES completion:nil];
}

#pragma mark - UITextFieldDelegate

- (BOOL)textFieldShouldReturn:(UITextField *)textField
{
    [textField resignFirstResponder];
    return YES;
}

- (void)textFieldDidBeginEditing:(UITextField *)textField
{
    self.scroll.contentInset = UIEdgeInsetsMake(0, 0, 230, 0);
    dispatch_async(dispatch_get_main_queue(), ^{
        CGRect r = [textField convertRect:textField.bounds toView:self.scroll];
        r.origin.y -= 70;
        [self.scroll scrollRectToVisible:r animated:YES];
    });
}

- (void)textFieldDidEndEditing:(UITextField *)textField
{
    self.scroll.contentInset = UIEdgeInsetsZero;
}

@end

#pragma mark - Install

UIWindow *MZOverlayInstall(void)
{
    if (gOverlayWindow) return gOverlayWindow;
    UIApplication *app = UIApplication.sharedApplication;
    UIWindowScene *scene = nil;
    for (UIScene *s in app.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        if (s.activationState == UISceneActivationStateForegroundActive) {
            scene = (UIWindowScene *)s;
            break;
        }
        if (!scene) scene = (UIWindowScene *)s;
    }
    if (!scene) return nil;

    UIWindow *window = [[MZOverlayWindow alloc] initWithWindowScene:scene];
    window.windowLevel = UIWindowLevelAlert + 100.0;
    window.backgroundColor = UIColor.clearColor;
    window.opaque = NO;
    if (@available(iOS 13.0, *)) window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    window.rootViewController = [MZOverlayController new];
    window.hidden = NO;
    gOverlayWindow = window;
    MZLog(@"оверлей: показан %.0fx%.0f", window.bounds.size.width, window.bounds.size.height);
    return window;
}