#ifndef ARCH_HOOKS_IOS_H
#define ARCH_HOOKS_IOS_H

#include "ArchHooks.h"

/* iPad/iPhone hooks (ios-port branch). */
class ArchHooks_iOS : public ArchHooks
{
public:
	void Init();
	RString GetArchName() const { return "iOS"; }
	void DumpDebugInfo();
	bool GoToURL( RString sUrl );
	float GetDisplayAspectRatio();
};

#ifdef ARCH_HOOKS
#error "More than one ArchHooks selected!"
#endif
#define ARCH_HOOKS ArchHooks_iOS

#endif
