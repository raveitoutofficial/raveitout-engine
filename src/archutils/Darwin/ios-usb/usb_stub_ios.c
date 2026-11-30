/* iOS has no libusb (and apps can't reach USB devices without an Apple
 * entitlement), so the cabinet I/O code (PIUIO etc.) links against these
 * stand-ins: no busses, no devices, every call fails. usb.h next to this file
 * is the libusb-compat 0.1 header (BSD-licensed alternative, see its notice).
 * (c) 2026 Rave It Out contributors. Unlicense (public domain). */
#include <stddef.h>
#include "usb.h"

usb_dev_handle *usb_open(struct usb_device *dev) { return NULL; }
int usb_close(usb_dev_handle *dev) { return -1; }
int usb_get_string(usb_dev_handle *dev, int index, int langid, char *buf, size_t buflen) { return -1; }
int usb_get_string_simple(usb_dev_handle *dev, int index, char *buf, size_t buflen) { return -1; }
int usb_bulk_write(usb_dev_handle *dev, int ep, const char *bytes, int size, int timeout) { return -1; }
int usb_bulk_read(usb_dev_handle *dev, int ep, char *bytes, int size, int timeout) { return -1; }
int usb_interrupt_write(usb_dev_handle *dev, int ep, const char *bytes, int size, int timeout) { return -1; }
int usb_interrupt_read(usb_dev_handle *dev, int ep, char *bytes, int size, int timeout) { return -1; }
int usb_control_msg(usb_dev_handle *dev, int requesttype, int request, int value, int index, char *bytes, int size, int timeout) { return -1; }
int usb_set_configuration(usb_dev_handle *dev, int configuration) { return -1; }
int usb_claim_interface(usb_dev_handle *dev, int interface) { return -1; }
int usb_release_interface(usb_dev_handle *dev, int interface) { return -1; }
int usb_set_altinterface(usb_dev_handle *dev, int alternate) { return -1; }
int usb_resetep(usb_dev_handle *dev, unsigned int ep) { return -1; }
int usb_clear_halt(usb_dev_handle *dev, unsigned int ep) { return -1; }
int usb_reset(usb_dev_handle *dev) { return -1; }
int usb_get_driver_np(usb_dev_handle *dev, int interface, char *name, unsigned int namelen) { return -1; }
int usb_detach_kernel_driver_np(usb_dev_handle *dev, int interface) { return -1; }
char *usb_strerror(void) { return "USB is not available on iOS"; }
void usb_init(void) { }
void usb_set_debug(int level) { }
int usb_find_busses(void) { return 0; }
int usb_find_devices(void) { return 0; }
struct usb_device *usb_device(usb_dev_handle *dev) { return NULL; }
struct usb_bus *usb_get_busses(void) { return NULL; }
