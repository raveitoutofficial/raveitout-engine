#ifndef INPUT_HANDLER_ANDROID_H
#define INPUT_HANDLER_ANDROID_H

#include "InputHandler.h"

/* Touch input for Android (android-port branch), ported from InputHandler_iOS.
 * The shell turns touches on the on-screen pump panels into
 * RIO_Android_PanelEvent() calls (any thread). Each panel acts as the key the
 * default pump keyboard mapping already uses (P1: Z Q S E C, P2: keypad
 * 1 7 5 9 3), so no extra mapping is needed. The touch's own timestamp is
 * kept, so judgments use when the finger landed, not when the frame ran. */
class InputHandler_Android : public InputHandler
{
public:
	InputHandler_Android();
	~InputHandler_Android();
	void Update();
	void GetDevicesAndDescriptions( vector<InputDeviceInfo> &vDevicesOut );
};

#endif
