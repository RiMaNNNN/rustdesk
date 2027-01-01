use super::*;
use std::sync::atomic::{AtomicBool, Ordering};

const CABLE: &str = "CABLE Input (VB-Audio Virtual Cable)";

/// The place that the device found for `wanted` has in a list of similar names.
fn place_of(wanted: &str) -> Option<usize> {
    let names = [
        "CABLE In 16ch (VB-Audio Virtual Cable)",
        "CABLE Input (VB-Audio Virtual Cable) 2",
        CABLE,
    ];
    find_output_device(wanted, || {
        (0..)
            .zip(names)
            .map(|(place, name)| (name.to_owned(), place))
            .collect()
    })
}

#[test]
fn the_device_with_exactly_the_wanted_name_plays() {
    assert_eq!(place_of(CABLE), Some(2));
}

#[test]
fn the_default_device_plays_when_the_wanted_one_is_gone() {
    for wanted in [
        "Speakers",
        "CABLE In",
        "cable input (vb-audio virtual cable)",
    ] {
        assert_eq!(place_of(wanted), None, "{wanted}");
    }
}

#[test]
fn the_default_device_plays_without_a_search_when_none_is_wanted() {
    let devices = || -> Vec<(String, usize)> { panic!("the devices were listed") };
    assert_eq!(find_output_device("", devices), None);
}

#[test]
fn an_audio_thread_asks_for_its_device_when_the_playback_starts() {
    static ASKED: AtomicBool = AtomicBool::new(false);
    let sender = start_audio_thread_on(|| {
        ASKED.store(true, Ordering::SeqCst);
        panic!("the test ends the audio thread before it opens a device")
    });
    let format = AudioFormat {
        sample_rate: 48_000,
        channels: 1,
        ..Default::default()
    };
    sender.send(MediaData::AudioFormat(format)).unwrap();
    let deadline = Instant::now() + Duration::from_secs(5);
    while !ASKED.load(Ordering::SeqCst) && Instant::now() < deadline {
        std::thread::sleep(MILLI1);
    }
    assert!(ASKED.load(Ordering::SeqCst));
}

#[cfg(feature = "flutter")]
#[test]
fn the_settings_get_the_playback_devices_as_a_json_list() {
    let outputs = crate::flutter_ffi::main_get_common("sound-outputs".to_owned());
    assert!(
        serde_json::from_str::<Vec<String>>(&outputs).is_ok(),
        "{outputs:?}"
    );
}
