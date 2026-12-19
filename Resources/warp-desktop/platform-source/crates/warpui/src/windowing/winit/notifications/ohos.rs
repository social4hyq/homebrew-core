use crate::WindowId;
use crate::notification::NotificationSendError;
use crate::windowing::winit::app::CustomEvent;
use crate::windowing::winit::notifications::NotificationInfo;
use crate::windowing::winit::proxy::EventLoopProxy;

fn report_notification_error(
    proxy: &EventLoopProxy<CustomEvent>,
    on_error: crate::platform::SendNotificationErrorCallback,
    message: String,
) {
    let error = NotificationSendError::Other {
        error_message: message,
    };
    let _ = proxy.send_event(CustomEvent::UpdateUIApp(Box::new(move |ctx| {
        on_error(error, ctx);
    })));
}

pub(super) async fn send_notification(
    notification_info: NotificationInfo,
    _window_id: WindowId,
    proxy: EventLoopProxy<CustomEvent>,
) {
    use openharmony_ability_plugin_notification::{NotificationClient, ShowNotificationRequest};

    let NotificationInfo {
        notification_content,
        on_error,
    } = notification_info;

    let Some(app) = super::super::ohos::openharmony_app() else {
        report_notification_error(
            &proxy,
            on_error,
            "OpenHarmony app handle is unavailable".to_owned(),
        );
        return;
    };

    let mut title = notification_content.title().trim().to_owned();
    if title.is_empty() {
        title = "Warp".to_owned();
    }
    let mut body = notification_content.body().trim().to_owned();
    if body.is_empty() {
        body = "Task finished".to_owned();
    }
    let tag = notification_content
        .data()
        .filter(|data| !data.trim().is_empty())
        .unwrap_or("warp-terminal")
        .to_owned();
    let silent = !notification_content.play_sound();

    let client = match NotificationClient::new(&app) {
        Ok(client) => client,
        Err(error) => {
            report_notification_error(
                &proxy,
                on_error,
                format!("Unable to create OHOS notification client: {error}"),
            );
            return;
        }
    };

    // The beta.8 ArkTS plugin forwards `additionalText: undefined` for an omitted
    // sender name, which OHOS notificationManager rejects with an invalid
    // parameter error. Supplying the title as sender_name keeps the value a
    // string (and the plugin avoids duplicating it in the body when it equals
    // the title).
    let request = ShowNotificationRequest::new(tag, title.clone(), body)
        .sender_name(title)
        .silent(silent);
    match client.show(request).await {
        Ok(true) => {
            log::info!("OHOS notification shown");
        }
        Ok(false) => {
            report_notification_error(
                &proxy,
                on_error,
                "OHOS notification was not accepted".to_owned(),
            );
        }
        Err(error) => {
            report_notification_error(
                &proxy,
                on_error,
                format!("OHOS notification failed: {error}"),
            );
        }
    }
}
