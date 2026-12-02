// Rave It Out for Android (android-port branch).
//
// The game itself is native (libraveitout.so, see cpp/main.cpp); this class only
// adds what Android allows from Java alone:
//  - immersive mode: the navigation bar is hidden, and a swipe up from the bottom
//    edge (easy to do by accident with the palm while playing on the pads) only
//    peeks the bars in; leaving takes a second swipe
//  - no Back-gesture swipes from the left/right edges over the pad row
package io.github.raveitoutofficial.raveitout;

import android.app.NativeActivity;
import android.graphics.Rect;
import android.os.Bundle;
import android.view.View;
import android.view.Window;
import android.view.WindowInsets;
import android.view.WindowInsetsController;

import java.util.Arrays;

public class RaveItOutActivity extends NativeActivity {
    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        final View decor = getWindow().getDecorView();
        decor.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> excludePadRow(v));
        hideSystemBars();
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

    // The pad row, same numbers as PanelRect() in cpp/main.cpp (bottom 20% of the
    // height, lifted 6% off the bottom edge). Android honours at most 200 dp of
    // exclusion per side edge; the row is ~80 dp tall. The bottom-edge Home
    // gesture can't be excluded - that's what immersive mode is for.
    private void excludePadRow(View v) {
        final int w = v.getWidth(), h = v.getHeight();
        if (w <= 0 || h <= 0) return;
        final int top = (int) (h - h * 0.06f - h * 0.20f), bottom = (int) (h - h * 0.06f);
        v.setSystemGestureExclusionRects(Arrays.asList(new Rect(0, top, w, bottom)));
    }
}
