package com.ryanheise.audioservice;

import static org.junit.Assert.*;
import android.content.Intent;
import android.view.KeyEvent;
import android.support.v4.media.session.MediaSessionCompat;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.StandardMethodCodec;
import io.flutter.plugin.common.MethodCall;
import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.List;
import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.annotation.Config;

@RunWith(RobolectricTestRunner.class)
@Config(manifest = Config.NONE, sdk = 28)
public class ServiceListenerRestoreTest {
    private final List<MethodCall> commands = new ArrayList<>();
    private Field handlerField;
    private Field readyField;
    private Object originalHandler;
    private boolean originalReady;
    private MediaSessionCompat.Callback callback;
    private Object dartChannel;

    @Before public void prepare() throws Exception {
        handlerField = AudioServicePlugin.class.getDeclaredField("audioHandlerInterface");
        handlerField.setAccessible(true);
        readyField = AudioServicePlugin.class.getDeclaredField("flutterReady");
        readyField.setAccessible(true);
        originalHandler = handlerField.get(null);
        originalReady = readyField.getBoolean(null);
        BinaryMessenger messenger = new BinaryMessenger() {
            @Override public void send(String name, ByteBuffer buffer) { send(name, buffer, null); }
            @Override public void send(String name, ByteBuffer buffer, BinaryReply reply) {
                if (buffer != null) {
                    ByteBuffer input = buffer.duplicate();
                    input.flip();
                    commands.add(StandardMethodCodec.INSTANCE.decodeMethodCall(input));
                }
            }
            @Override public void setMessageHandler(String channel, BinaryMessageHandler handler) {}
        };
        Constructor<?> constructor = Class.forName(AudioServicePlugin.class.getName() + "$AudioHandlerInterface")
            .getDeclaredConstructor(BinaryMessenger.class);
        constructor.setAccessible(true);
        dartChannel = constructor.newInstance(messenger);
        handlerField.set(null, dartChannel);
        readyField.setBoolean(null, true);
        Constructor<?> sessionCallback = Class.forName(AudioService.class.getName() + "$MediaSessionCallback")
            .getDeclaredConstructor(AudioService.class);
        sessionCallback.setAccessible(true);
        callback = (MediaSessionCompat.Callback) sessionCallback.newInstance(new AudioService());
    }

    @After public void cleanup() throws Exception {
        AudioService.init(null);
        handlerField.set(null, originalHandler);
        readyField.setBoolean(null, originalReady);
    }

    @Test public void existingEngineReattachesAfterServiceWasDestroyed() {
        // Reproduce onDestroy's null listener while the channel/engine remains alive.
        AudioService.init(null);
        callback.onSkipToNext();
        assertTrue("Unpatched behavior drops the command", commands.isEmpty());
        assertFalse(AudioService.hasServiceListener());
        AudioServicePlugin.restoreServiceListener();
        assertTrue(AudioService.hasServiceListener());
        callback.onSkipToNext();
        callback.onSkipToPrevious();
        assertEquals("skipToNext", commands.get(0).method);
        assertEquals("skipToPrevious", commands.get(1).method);
        AudioService.init(null);
        AudioServicePlugin.restoreServiceListener();
        callback.onPause();
        callback.onPlay();
        assertEquals("pause", commands.get(2).method);
        assertEquals("play", commands.get(3).method);
    }

    @Test public void notificationPendingIntentAndLockscreenCommandsReachTheSameDartChannel() {
        AudioService.init(null);
        AudioServicePlugin.restoreServiceListener();
        assertTrue(callback.onMediaButtonEvent(new Intent(Intent.ACTION_MEDIA_BUTTON)
            .putExtra(Intent.EXTRA_KEY_EVENT, new KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_MEDIA_NEXT))));
        assertEquals("click", commands.get(0).method);
        assertEquals(1, ((java.util.Map<?, ?>) commands.get(0).arguments).get("button"));
        callback.onSkipToNext();
        assertEquals("skipToNext", commands.get(1).method);
        callback.onSkipToPrevious();
        assertEquals("skipToPrevious", commands.get(2).method);
    }

    @Test public void coldEngineDoesNotInstallAnInvalidListener() throws Exception {
        handlerField.set(null, null);
        AudioService.init(null);
        AudioServicePlugin.restoreServiceListener();
        assertFalse(AudioService.hasServiceListener());
    }
}
