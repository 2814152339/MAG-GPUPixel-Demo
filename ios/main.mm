#import <UIKit/UIKit.h>
#import "PixelEngine.h"

@interface DemoController : UIViewController <UIImagePickerControllerDelegate, UINavigationControllerDelegate>
- (void)processIfNeeded;
@end

@implementation DemoController {
    UIImageView *_preview;
    UILabel *_status;
    UIButton *_compare;
    NSArray<UISlider *> *_sliders;
    UIImage *_original;
    UIImage *_filtered;
    BOOL _showOriginal;
    BOOL _needsProcess;
    NSUInteger _generation;
    dispatch_queue_t _renderQueue;
}

- (UIButton *)button:(NSString *)title action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    b.backgroundColor = UIColor.secondarySystemBackgroundColor;
    b.layer.cornerRadius = 8;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    _renderQueue = dispatch_queue_create("net.mag.gpupixeldemo.render", DISPATCH_QUEUE_SERIAL);
    UILabel *title = [[UILabel alloc] init];
    title.text = @"GPUPixel Demo";
    title.font = [UIFont boldSystemFontOfSize:24];
    UILabel *note = [[UILabel alloc] init];
    note.text = @"夸张低质预设演示 · 非官方默认效果";
    note.font = [UIFont systemFontOfSize:12];
    note.textColor = UIColor.secondaryLabelColor;
    _preview = [[UIImageView alloc] init];
    _preview.contentMode = UIViewContentModeScaleAspectFit;
    _preview.backgroundColor = UIColor.blackColor;
    _preview.clipsToBounds = YES;
    _compare = [self button:@"看原图" action:@selector(compare)];
    _compare.enabled = NO;
    UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[
        [self button:@"选照片" action:@selector(choosePhoto)],
        [self button:@"拍照" action:@selector(takePhoto)],
        [self button:@"应用" action:@selector(applyEffects)], _compare]];
    buttons.axis = UILayoutConstraintAxisHorizontal;
    buttons.distribution = UIStackViewDistributionFillEqually;
    buttons.spacing = 8;
    NSMutableArray<UISlider *> *sliders = [NSMutableArray array];
    NSMutableArray<UIView *> *rows = [NSMutableArray array];
    for (NSString *name in @[@"瘦脸", @"大眼", @"磨皮", @"美白"]) {
        UILabel *label = [[UILabel alloc] init];
        label.text = name;
        label.font = [UIFont systemFontOfSize:14];
        [label.widthAnchor constraintEqualToConstant:42].active = YES;
        UISlider *slider = [[UISlider alloc] init];
        slider.minimumValue = 0;
        slider.maximumValue = 1;
        slider.value = sliders.count < 2 ? 0 : 1;
        slider.accessibilityLabel = name;
        [sliders addObject:slider];
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[label,slider]];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.spacing = 8;
        row.alignment = UIStackViewAlignmentCenter;
        [rows addObject:row];
    }
    _sliders = sliders;
    UIStackView *adjustments = [[UIStackView alloc] initWithArrangedSubviews:rows];
    adjustments.axis = UILayoutConstraintAxisVertical;
    adjustments.distribution = UIStackViewDistributionFillEqually;
    adjustments.spacing = 2;
    _status = [[UILabel alloc] init];
    _status.text = @"准备本机 GPUPixel 滤镜…";
    _status.numberOfLines = 2;
    _status.font = [UIFont systemFontOfSize:12];
    _status.textColor = UIColor.secondaryLabelColor;
    for (UIView *v in @[title, note, _preview, adjustments, buttons, _status]) {
        v.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:v];
    }
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [title.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
        [title.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
        [title.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [title.heightAnchor constraintEqualToConstant:30],
        [note.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [note.trailingAnchor constraintEqualToAnchor:title.trailingAnchor],
        [note.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:4],
        [note.heightAnchor constraintEqualToConstant:20],
        [_preview.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [_preview.trailingAnchor constraintEqualToAnchor:title.trailingAnchor],
        [_preview.topAnchor constraintEqualToAnchor:note.bottomAnchor constant:8],
        [_preview.bottomAnchor constraintEqualToAnchor:adjustments.topAnchor constant:-8],
        [adjustments.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [adjustments.trailingAnchor constraintEqualToAnchor:title.trailingAnchor],
        [adjustments.heightAnchor constraintEqualToConstant:132],
        [adjustments.bottomAnchor constraintEqualToAnchor:buttons.topAnchor constant:-8],
        [buttons.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [buttons.trailingAnchor constraintEqualToAnchor:title.trailingAnchor],
        [buttons.heightAnchor constraintEqualToConstant:44],
        [buttons.bottomAnchor constraintEqualToAnchor:_status.topAnchor constant:-8],
        [_status.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [_status.trailingAnchor constraintEqualToAnchor:title.trailingAnchor],
        [_status.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-8],
        [_status.heightAnchor constraintEqualToConstant:36]
    ]];
    [self setPhoto:[self sampleImage]];
}

- (UIImage *)sampleImage {
    // Hand-drawn synthetic test card; no real person's photograph is bundled.
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(360, 480)];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        for (NSInteger y=0; y<480; y+=12) for (NSInteger x=0; x<360; x+=12) {
            [[UIColor colorWithHue:(CGFloat)x/360 saturation:0.6 brightness:((x+y)/12)%2 ? 0.8 : 0.6 alpha:1] setFill];
            UIRectFill(CGRectMake(x,y,12,12));
        }
        [[UIColor colorWithRed:0.84 green:0.62 blue:0.46 alpha:1] setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(65,70,230,310)] fill];
        [UIColor.darkGrayColor setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(110,165,28,18)] fill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(222,165,28,18)] fill];
        [[UIColor colorWithRed:0.55 green:0.12 blue:0.2 alpha:1] setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(140,295,80,22)] fill];
        for (NSInteger i=0;i<90;i++) {
            [[UIColor colorWithWhite:0.2 alpha:0.18] setFill];
            UIRectFill(CGRectMake(85+(i*37)%185,210+(i*19)%70,2,2));
        }
        [@"SYNTHETIC SAMPLE" drawAtPoint:CGPointMake(15,435) withAttributes:@{
            NSFontAttributeName:[UIFont boldSystemFontOfSize:18], NSForegroundColorAttributeName:UIColor.whiteColor}];
    }];
}

- (void)setPhoto:(UIImage *)photo {
    _generation++;
    _original = photo;
    _filtered = nil;
    _showOriginal = NO;
    _preview.image = photo;
    _compare.enabled = NO;
    _needsProcess = YES;
    [self processIfNeeded];
}

- (void)processIfNeeded {
    if (!_needsProcess || !_original || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    _needsProcess = NO;
    NSUInteger generation = _generation;
    UIImage *input = _original;
    CGFloat slim = _sliders[0].value, eye = _sliders[1].value;
    CGFloat smoothing = _sliders[2].value, whitening = _sliders[3].value;
    _status.text = @"GPUPixel 本机处理…";
    __weak DemoController *weakSelf = self;
    dispatch_async(_renderQueue, ^{
        @autoreleasepool {
            CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
            NSError *error = nil;
            UIImage *result = [PixelEngine processImage:input slim:slim eye:eye smoothing:smoothing whitening:whitening error:&error];
            double elapsed = (CFAbsoluteTimeGetCurrent()-start)*1000;
            dispatch_async(dispatch_get_main_queue(), ^{
                DemoController *self = weakSelf;
                if (!self || generation != self->_generation) return;
                if (!result) {
                    self->_status.text = [NSString stringWithFormat:@"处理失败：%@", error.localizedDescription ?: @"未返回滤镜图像"];
                    return;
                }
                self->_filtered = result;
                self->_preview.image = result;
                self->_compare.enabled = YES;
                [self->_compare setTitle:@"看原图" forState:UIControlStateNormal];
                self->_status.text = [NSString stringWithFormat:@"GPUPixel v1.3.1 · %.0f ms · 本机处理\n调好滑条后点“应用”；照片不上传。",elapsed];
            });
        }
    });
}

- (void)applyEffects {
    if (!_original) return;
    _generation++;
    _needsProcess = YES;
    _showOriginal = NO;
    _compare.enabled = NO;
    [self processIfNeeded];
}

- (void)compare {
    if (!_filtered) return;
    _showOriginal = !_showOriginal;
    _preview.image = _showOriginal ? _original : _filtered;
    [_compare setTitle:_showOriginal ? @"看效果" : @"看原图" forState:UIControlStateNormal];
}

- (void)choosePhoto { [self openPicker:UIImagePickerControllerSourceTypePhotoLibrary]; }
- (void)takePhoto { [self openPicker:UIImagePickerControllerSourceTypeCamera]; }
- (void)openPicker:(UIImagePickerControllerSourceType)source {
    if (![UIImagePickerController isSourceTypeAvailable:source]) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"无法使用相机" message:@"请改用“选照片”。" preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }
    UIImagePickerController *picker = [[UIImagePickerController alloc] init];
    picker.delegate = self;
    picker.sourceType = source;
    if (source == UIImagePickerControllerSourceTypeCamera && [UIImagePickerController isCameraDeviceAvailable:UIImagePickerControllerCameraDeviceFront]) picker.cameraDevice = UIImagePickerControllerCameraDeviceFront;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)imagePickerController:(UIImagePickerController *)picker didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey,id> *)info {
    UIImage *image = info[UIImagePickerControllerOriginalImage];
    [picker dismissViewControllerAnimated:YES completion:^{ if (image) [self setPhoto:image]; }];
}
- (void)imagePickerControllerDidCancel:(UIImagePickerController *)picker { [picker dismissViewControllerAnimated:YES completion:nil]; }
@end

@interface DemoDelegate : UIResponder <UIApplicationDelegate>
@property(nonatomic,strong) UIWindow *window;
@end
@implementation DemoDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [[DemoController alloc] init];
    [self.window makeKeyAndVisible];
    return YES;
}
- (void)applicationDidBecomeActive:(UIApplication *)application { [(DemoController *)self.window.rootViewController processIfNeeded]; }
@end

int main(int argc, char *argv[]) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(DemoDelegate.class)); }
}
