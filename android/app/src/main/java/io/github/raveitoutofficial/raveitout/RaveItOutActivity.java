// Rave It Out for Android (android-port branch).
//
// The game itself is native (libraveitout.so, see cpp/main.cpp); this class only
// adds what Android allows from Java alone:
//  - immersive mode: the navigation bar is hidden, and a swipe up from the bottom
//    edge (easy to do by accident with the palm while playing on the pads) only
//    peeks the bars in; leaving takes a second swipe
//  - no Back-gesture swipes from the left/right edges over the pad row
//  - the pad-layout message and the Back / Operator menu (the shell's two
//    buttons call showMessage / showKeysMenu)
//  - the camera cutout's height, so in portrait the game sits below it
package io.github.raveitoutofficial.raveitout;

import android.app.AlertDialog;
import android.app.NativeActivity;
import android.graphics.Rect;
import android.os.Build;
import android.os.Bundle;
import android.view.View;
import android.view.Window;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.window.OnBackInvokedDispatcher;
import android.widget.Toast;

import java.util.Arrays;

public class RaveItOutActivity extends NativeActivity {
    // NativeActivity loads the library for its own use; loading it here too
    // (same library) lets Java find nativeKey().
    static { System.loadLibrary("raveitout"); }

    // Keys the pads don't have (AndroidBridge.h): 10 Back P1, 11 Back P2, 12 Operator.
    private static final int KEY_BACK_P1 = 10, KEY_BACK_P2 = 11, KEY_OPERATOR = 12;
    private native void nativeKey(int key);
    // How far the camera cutout reaches down from the top (portrait): the game
    // picture goes below it.
    private native void nativeInsets(int top);

    // Called by the shell (cpp/main.cpp) from its own thread.
    @SuppressWarnings("unused")
    public void showMessage(String text) {
        runOnUiThread(() -> Toast.makeText(this, text, Toast.LENGTH_SHORT).show());
    }

    @SuppressWarnings("unused")
    public void showKeysMenu() {
        runOnUiThread(() -> {
            final String[] items = { "Back (Player 1)", "Back (Player 2)", "Operator Menu" };
            final int[] keys = { KEY_BACK_P1, KEY_BACK_P2, KEY_OPERATOR };
            new AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
                .setItems(items, (d, which) -> nativeKey(keys[which]))
                .setOnDismissListener(d -> hideSystemBars())
                .show();
        });
    }

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        final View decor = getWindow().getDecorView();
        decor.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> excludePadRow(v));
        decor.setOnApplyWindowInsetsListener((v, insets) -> {
            nativeInsets(insets.getInsets(WindowInsets.Type.displayCutout()).top);
            return v.onApplyWindowInsets(insets);
        });
        hideSystemBars();
        // The Back gesture / button is P1's Back key in the game. Android 13+
        // delivers Back here (not to the native key queue), and by default it
        // would close the app.
        if (Build.VERSION.SDK_INT >= 33)
            getOnBackInvokedDispatcher().registerOnBackInvokedCallback(
                OnBackInvokedDispatcher.PRIORITY_DEFAULT, () -> nativeKey(KEY_BACK_P1));
    }

    @Override
    @SuppressWarnings("deprecation")
    public void onBackPressed() {   // Android 12 (no OnBackInvokedDispatcher)
        nativeKey(KEY_BACK_P1);
    }

    @Override
    public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        if (hasFocus) hideSystemBars();   // Android shows them again after dialogs, recents...
    }

    private void hideSystemBars() {
        Window w = getWindow();
        w.setDecorFitsSystemWindows(false);
        WindowInsetsController c = w.getInsetsController();
        if (c == null) return;
        c.setSystemBarsBehavior(WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
        c.hide(WindowInsets.Type.systemBars());
    }

    // The lower part of the screen, where the pads are (see ComputePanels() in
    // cpp/main.cpp), in either orientation. Android honours at most 200 dp of
    // exclusion per side edge, so it's the bottom 200 dp above the lift. The
    // bottom-edge Home gesture can't be excluded - that's what immersive mode is for.
    private void excludePadRow(View v) {
        final int w = v.getWidth(), h = v.getHeight();
        if (w <= 0 || h <= 0) return;
        final int bottom = (int) (h - h * 0.04f);
        final int top = Math.max(0, bottom - (int) (200 * getResources().getDisplayMetrics().density));
        v.setSystemGestureExclusionRects(Arrays.asList(new Rect(0, top, w, bottom)));
    }
}
