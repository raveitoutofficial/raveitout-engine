#ifndef INPUT_HANDLER_IOS_H
#define INPUT_HANDLER_IOS_H

#include "InputHandler.h"

/* Touch input for iPad/iPhone (ios-port branch).
 * The app shell turns touches on the on-screen pump panels into
 * RIO_iOS_PanelEvent() calls (any thread). Each panel acts as the key the
 * default pump keyboard mapping already uses (P1: Z Q S E C, P2: keypad
 * 1 7 5 9 3), so no extra mapping is needed. The touch's own timestamp is
 * kept, so judgments use when the finger landed, not when the frame ran. */
class InputHandler_iOS : public InputHandler
{
public:
	InputHandler_iOS();
	~InputHandler_iOS();
	void Update();
	void GetDevicesAndDescriptions( vector<InputDeviceInfo> &vDevicesOut );
};

#endif
