#import <UIKit/UIKit.h>
#import "AGAdapterHelper.h"
#import "AGAppDataStore.h"
#import "AGAppTheme.h"
#import "AGGatewayViewController.h"
#import "AGInspectViewController.h"
#import "AGNetworkViewController.h"
#import "AGToolsViewController.h"

@interface AGAppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation AGAppDelegate

- (UINavigationController *)wrapTab:(UIViewController *)vc
                              title:(NSString *)title
                             symbol:(NSString *)symbol
                     selectedSymbol:(NSString *)selectedSymbol {
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.navigationBar.prefersLargeTitles = YES;
    nav.navigationBar.tintColor = [AGTheme accentBlue];

    UINavigationBarAppearance *navApp = [[UINavigationBarAppearance alloc] init];
    [navApp configureWithDefaultBackground];
    navApp.backgroundColor = [[AGTheme canvasColor] colorWithAlphaComponent:0.88];
    navApp.shadowColor = [UIColor clearColor];
    nav.navigationBar.standardAppearance = navApp;
    nav.navigationBar.scrollEdgeAppearance = navApp;

    UIImage *img = [UIImage systemImageNamed:symbol];
    UIImage *sel = [UIImage systemImageNamed:selectedSymbol] ?: img;
    nav.tabBarItem = [[UITabBarItem alloc] initWithTitle:title image:img selectedImage:sel];
    return nav;
}

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    self.window.tintColor = [AGTheme accentBlue];

    UINavigationController *t1 = [self wrapTab:[[AGGatewayViewController alloc] init]
                                         title:AGL(@"网关", @"Gateway")
                                        symbol:@"bolt.horizontal.circle"
                                selectedSymbol:@"bolt.horizontal.circle.fill"];

    UINavigationController *t2 = [self wrapTab:[[AGNetworkViewController alloc] init]
                                         title:AGL(@"网络", @"Network")
                                        symbol:@"network"
                                selectedSymbol:@"network"];

    UINavigationController *t3 = [self wrapTab:[[AGInspectViewController alloc] init]
                                         title:AGL(@"审计", @"Inspect")
                                        symbol:@"waveform.path.ecg"
                                selectedSymbol:@"waveform.path.ecg"];

    UINavigationController *t4 = [self wrapTab:[[AGToolsViewController alloc] init]
                                         title:AGL(@"工具", @"Tools")
                                        symbol:@"wrench.and.screwdriver"
                                selectedSymbol:@"wrench.and.screwdriver.fill"];

    UITabBarController *tabs = [[UITabBarController alloc] init];
    tabs.viewControllers = @[t1, t2, t3, t4];
    tabs.tabBar.tintColor = [AGTheme accentBlue];
    tabs.tabBar.unselectedItemTintColor = [AGTheme textSecondary];

    UITabBarAppearance *tabApp = [[UITabBarAppearance alloc] init];
    [tabApp configureWithDefaultBackground];
    tabApp.backgroundColor = [[AGTheme cardColor] colorWithAlphaComponent:0.92];
    tabs.tabBar.standardAppearance = tabApp;
    if (@available(iOS 15.0, *)) {
        tabs.tabBar.scrollEdgeAppearance = tabApp;
    }

    self.window.rootViewController = tabs;
    [self.window makeKeyAndVisible];
    [[AGAppDataStore shared] handleEnterForeground];
    return YES;
}

- (void)applicationWillEnterForeground:(UIApplication *)application {
    [[AGAppDataStore shared] handleEnterForeground];
}

- (void)applicationDidEnterBackground:(UIApplication *)application {
    [[AGAppDataStore shared] handleEnterBackground];
}

@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([AGAppDelegate class]));
    }
}
