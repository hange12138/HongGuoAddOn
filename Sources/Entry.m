// HongGuoAddOn 入口：宿主启动时 dlopen 本 framework，constructor
// 只做注册（设置页 + 伪内置页），不初始化 JS 核心、不发网络请求，
// 避免拖慢宿主启动。页面打开时才懒加载核心。
#import <Foundation/Foundation.h>

extern void HongGuoAddOnRegister(void);

__attribute__((constructor))
static void HongGuoAddOnConstructor(void) {
    @autoreleasepool {
        HongGuoAddOnRegister();
    }
}
