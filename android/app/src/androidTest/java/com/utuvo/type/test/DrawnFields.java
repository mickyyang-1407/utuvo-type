package com.utuvo.type.test;

import android.content.Context;
import android.text.Editable;
import android.text.InputType;
import android.text.Selection;
import android.view.MotionEvent;
import android.view.View;
import android.view.inputmethod.BaseInputConnection;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.ExtractedText;
import android.view.inputmethod.ExtractedTextRequest;
import android.view.inputmethod.InputConnection;
import android.view.inputmethod.InputMethodManager;

/** 自己畫輸入框的App（Compose、Flutter這類）：一個畫面元件裡有兩格，上半一格、下半一格，編號一樣。 */
public class DrawnFields extends View {
    private final Editable[] cells = { Editable.Factory.getInstance().newEditable(""), Editable.Factory.getInstance().newEditable("") };
    private int at = 0;

    DrawnFields(Context c) {
        super(c);
        setId(R.id.drawn);
        setContentDescription("drawn");
        setFocusableInTouchMode(true);
        for (Editable cell : cells) Selection.setSelection(cell, 0);
    }

    @Override public boolean onCheckIsTextEditor() { return true; }

    @Override public boolean onTouchEvent(MotionEvent e) {
        if (e.getAction() != MotionEvent.ACTION_UP) return true;
        int cell = e.getY() < 100 * getResources().getDisplayMetrics().density ? 0 : 1;
        InputMethodManager keyboard = getContext().getSystemService(InputMethodManager.class);
        requestFocus();
        if (cell != at) { at = cell; keyboard.restartInput(this); }   // 換一格：系統只知道同一個元件重新連線
        keyboard.showSoftInput(this, 0);
        return true;
    }

    @Override public InputConnection onCreateInputConnection(EditorInfo info) {
        final Editable text = cells[at];
        info.inputType = InputType.TYPE_CLASS_TEXT;
        info.initialSelStart = Selection.getSelectionStart(text);
        info.initialSelEnd = Selection.getSelectionEnd(text);
        return new BaseInputConnection(this, true) {
            @Override public Editable getEditable() { return text; }
            @Override public ExtractedText getExtractedText(ExtractedTextRequest request, int flags) {
                ExtractedText all = new ExtractedText();
                all.text = text.toString();
                all.selectionStart = Selection.getSelectionStart(text);
                all.selectionEnd = Selection.getSelectionEnd(text);
                return all;
            }
        };
    }
}
