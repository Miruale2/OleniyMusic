package com.ryanheise.audioservice;

import static org.junit.Assert.*;

import android.support.v4.media.session.PlaybackStateCompat;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.annotation.Config;

@RunWith(RobolectricTestRunner.class)
@Config(manifest = Config.NONE, sdk = 35)
public class MediaControlIconTest {
    // No engine/service startup is needed: built-in resource lookup must work
    // directly, without getIdentifier (or even an attached application).
    private final AudioService service = new AudioService();

    @Test public void missingReleaseIconExplainsAndroid13NotificationFailure() {
        IllegalArgumentException error = assertThrows(IllegalArgumentException.class,
            () -> new PlaybackStateCompat.CustomAction.Builder("stop", "Stop", 0));
        assertTrue(error.getMessage().contains("icon resource id"));
    }

    @Test public void allDartControlNamesResolveToCompileTimeResourceIds() {
        assertIcon("play_arrow", R.drawable.audio_service_play_arrow);
        assertIcon("pause", R.drawable.audio_service_pause);
        assertIcon("stop", R.drawable.audio_service_stop);
        assertIcon("skip_next", R.drawable.audio_service_skip_next);
        assertIcon("skip_previous", R.drawable.audio_service_skip_previous);
        assertIcon("fast_forward", R.drawable.audio_service_fast_forward);
        assertIcon("fast_rewind", R.drawable.audio_service_fast_rewind);
    }

    @Test public void android13CustomControlsCanBePublishedWithRealIcons() {
        assertAction("stop", PlaybackStateCompat.ACTION_STOP, R.drawable.audio_service_stop);
        assertAction("fast_forward", PlaybackStateCompat.ACTION_FAST_FORWARD,
            R.drawable.audio_service_fast_forward);
        assertAction("fast_rewind", PlaybackStateCompat.ACTION_REWIND,
            R.drawable.audio_service_fast_rewind);
        assertNull(service.createCustomAction(new MediaControl(
            "drawable/audio_service_pause", "Pause", PlaybackStateCompat.ACTION_PAUSE, null)));
    }

    private void assertIcon(String name, int expected) {
        assertNotEquals(0, expected);
        assertEquals(expected, service.getResourceId("drawable/audio_service_" + name));
    }

    private void assertAction(String name, long actionCode, int expectedIcon) {
        PlaybackStateCompat.CustomAction action = service.createCustomAction(new MediaControl(
            "drawable/audio_service_" + name, name, actionCode, null));
        assertNotNull(action);
        assertEquals(expectedIcon, action.getIcon());
        PlaybackStateCompat state = new PlaybackStateCompat.Builder()
            .addCustomAction(action)
            .setState(PlaybackStateCompat.STATE_PLAYING, 0, 1)
            .build();
        assertEquals(1, state.getCustomActions().size());
    }
}
