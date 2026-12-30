#include <linux/module.h>
#include <linux/export-internal.h>
#include <linux/compiler.h>

#define INCLUDE_VERMAGIC
#include <linux/vermagic.h>

MODULE_INFO(vermagic, VERMAGIC_STRING);
MODULE_INFO(name, "sprdwl_ng");

__visible struct module __this_module
__section(".gnu.linkonce.this_module") = {
	.name = KBUILD_MODNAME,
	.init = init_module,
#ifdef CONFIG_MODULE_UNLOAD
	.exit = cleanup_module,
#endif
	.arch = MODULE_ARCH_INIT,
};

MODULE_INFO(depends, "cfg80211,uwe5621_bsp_sdio");
MODULE_LICENSE("GPL");
MODULE_AUTHOR("Spreadtrum WCN Division");
MODULE_DESCRIPTION("Spreadtrum Wireless LAN Driver (ndo_siocdevprivate backport)");
MODULE_ALIAS("of:N*T*Csprd,unisoc-wifiC*");
MODULE_ALIAS("of:N*T*Csprd,unisoc-wifi");
MODULE_ALIAS("wlan-unisoc");
