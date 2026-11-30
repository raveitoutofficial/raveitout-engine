/* iOS has no serial ports an app can open (ios-port branch). */
#if defined(__APPLE__)
#include <TargetConditionals.h>
#if TARGET_OS_IOS
#include "arch/COM/serial.h"

std::vector<serial::PortInfo> serial::list_ports()
{
	return std::vector<serial::PortInfo>();
}
#endif
#endif
/* (c) 2026 Rave It Out contributors. Unlicense (public domain). */
