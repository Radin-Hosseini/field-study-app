# Field Study App – heart rate during online meetings

A Flutter app for a research field study on **stress and workload in online meetings**. Participants wear a **Polar heart-rate chest strap**. The app finds their upcoming online meetings in the phone calendar, reminds them to put on the strap, records heart-rate data during the meeting and asks a short workload questionnaire afterwards.

Built during my job as a student research assistant.

## What it does

- **Setup:** participant ID, choice of the calendars to scan and the link to the online survey
- **Meeting detection:** scans the selected calendars for upcoming online meetings and lists them
- **Reminders:** local notifications before each meeting ("put on the chest strap"); tapping the notification opens the recording screen directly. Follow-up reminders after a meeting has ended
- **Recording:** connects to a Polar chest strap via Bluetooth, warns when the strap battery is low, and records heart-rate data in a session that keeps running in the background (foreground service)
- **Questionnaire:** NASA-TLX workload questionnaire right after the meeting
- **Online survey:** opens a SoSci Survey link and passes the participant ID, so app data and survey answers can be matched
- **Help screens** for participants, e.g. when their calendar is missing from the list

## Study flow

```
calendar scan ──► reminder before meeting ──► record heart rate (Polar)
                                                     │
                                                     ▼
                         online survey ◄── NASA-TLX after meeting
```

## Tech

Flutter / Dart · [polar](https://pub.dev/packages/polar) (Polar SDK) · device_calendar · flutter_local_notifications · flutter_foreground_task · shared_preferences · url_launcher

## Run it

You need Flutter, a phone and a Polar chest strap (e.g. Polar H10).

```bash
git clone https://github.com/Radin-Hosseini/field-study-app.git
cd field-study-app
flutter pub get
flutter run
```

On iOS, set your own Apple development team in Xcode. The survey link in the app is a placeholder and can be changed in the setup screen.

The app is in German, because the study participants were German-speaking.
