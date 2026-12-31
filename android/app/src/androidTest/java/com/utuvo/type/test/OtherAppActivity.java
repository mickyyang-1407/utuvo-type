package com.utuvo.type.test;

import android.app.Activity;
import android.os.Bundle;
import android.text.InputType;
import android.webkit.WebView;
import android.widget.EditText;
import android.widget.LinearLayout;

/** 測試用的「別的App」。用Java寫：它在自己的程序裡跑，那裡沒有App帶的Kotlin程式庫。 */
public class OtherAppActivity extends Activity {
    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        // 裝成很慢的手機：轉向後重建時，畫面晚幾毫秒才出來。
        if (state != null) android.os.SystemClock.sleep(getIntent().getIntExtra("slow", 0));
        LinearLayout page = new LinearLayout(this);
        page.setOrientation(LinearLayout.VERTICAL);
        page.setFitsSystemWindows(true);
        add(page, R.id.message, "message", InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_CAP_SENTENCES, null);
        add(page, R.id.search, "search", InputType.TYPE_CLASS_TEXT, "Search");
        add(page, R.id.secret, "secret", InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD, null);
        add(page, R.id.code, "code", InputType.TYPE_CLASS_TEXT, "Enter verification code");
        add(page, android.view.View.NO_ID, "noid", InputType.TYPE_CLASS_TEXT, null);
        add(page, android.view.View.NO_ID, "noid2", InputType.TYPE_CLASS_TEXT, null);
        if (getIntent().getBooleanExtra("drawn", false)) {
            page.removeAllViews();
            page.addView(new DrawnFields(this), new LinearLayout.LayoutParams(-1, -1));
        }
        if (getIntent().getBooleanExtra("web", false)) {
            page.removeAllViews();
            WebView web = new WebView(this);
            web.setId(R.id.web);
            web.setContentDescription("web");
            web.loadDataWithBaseURL("https://example.test/", "<body><input style='position:absolute;top:20px;left:10px;width:250px;height:60px'>"
                + "<input style='position:absolute;top:120px;left:10px;width:250px;height:60px'></body>", "text/html", "utf-8", null);
            page.addView(web, new LinearLayout.LayoutParams(-1, -1));
        }
        String review = getIntent().getStringExtra("review");
        if (review != null) {
            page.removeAllViews();
            EditText target = new EditText(this) {
                @Override public android.view.inputmethod.InputConnection onCreateInputConnection(android.view.inputmethod.EditorInfo info) {
                    android.view.inputmethod.InputConnection ic = super.onCreateInputConnection(info);
                    if (ic == null || !"reject".equals(review)) return ic;
                    return new android.view.inputmethod.InputConnectionWrapper(ic, false) {
                        @Override public boolean commitText(CharSequence text, int position) {
                            return !"NO".contentEquals(text) && super.commitText(text, position);
                        }
                    };
                }
            };
            target.setId(R.id.message);
            target.setContentDescription("remoteInput");
            target.setInputType(InputType.TYPE_CLASS_TEXT);
            if (!"empty".equals(review)) target.setText("OK");
            if ("limit".equals(review)) target.setFilters(new android.text.InputFilter[]{new android.text.InputFilter.LengthFilter(2)});
            target.setSelection(target.length());
            page.addView(target, new LinearLayout.LayoutParams(-1, -2));
        }
        setContentView(page);
    }

    private void add(LinearLayout page, int id, String name, int type, String hint) {
        EditText field = new EditText(this);
        field.setId(id);
        field.setInputType(type);
        field.setHint(hint);
        field.setTag(name);
        field.setContentDescription(name);
        page.addView(field, new LinearLayout.LayoutParams(-1, (int) (44 * getResources().getDisplayMetrics().density)));
    }
}
