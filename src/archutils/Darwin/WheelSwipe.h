#ifndef WHEEL_SWIPE_H
#define WHEEL_SWIPE_H

/* Touchpad swipes on the song wheel (macOS). SMMain.mm adds songs to move
 * from Cocoa scroll events on the main thread (+ = next, - = previous); the
 * HID input handler applies them on the game thread each frame. */
void MacOSX_AddWheelSwipeSteps( int iSteps );
void MacOSX_ApplyWheelSwipes();

#endif

/*
 * (c) 2026 Rave It Out contributors. Unlicense (public domain).
 */
