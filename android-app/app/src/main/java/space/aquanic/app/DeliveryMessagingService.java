package space.aquanic.app;

import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Intent;
import android.os.Build;
import android.util.Log;

import androidx.core.app.NotificationCompat;
import androidx.core.app.NotificationManagerCompat;

import com.google.firebase.messaging.FirebaseMessagingService;
import com.google.firebase.messaging.RemoteMessage;

import java.util.Map;

public class DeliveryMessagingService extends FirebaseMessagingService {
    private static final String CHANNEL_ID = "delivery_orders";

    @Override
    public void onNewToken(String token) {
        super.onNewToken(token);
        getSharedPreferences("aquanic_delivery", MODE_PRIVATE).edit().putString("fcm_token", token).apply();
        String accessToken = getSharedPreferences("aquanic_delivery", MODE_PRIVATE).getString("access_token", "");
        if (!accessToken.isEmpty()) {
            // MainActivity refreshes registration whenever an authenticated session is opened.
            Log.i("AquanicFCM", "FCM token refreshed; it will be registered on next app session.");
        }
    }

    @Override
    public void onMessageReceived(RemoteMessage message) {
        super.onMessageReceived(message);
        Map<String, String> data = message.getData();
        String title = message.getNotification() != null && message.getNotification().getTitle() != null
            ? message.getNotification().getTitle() : "New Aquanic delivery";
        String text = message.getNotification() != null && message.getNotification().getBody() != null
            ? message.getNotification().getBody() : "A new order has been assigned to you.";
        String orderId = data.get("order_id");
        showOrderNotification(title, text, orderId);
    }

    private void showOrderNotification(String title, String text, String orderId) {
        NotificationManager manager = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationChannel channel = new NotificationChannel(
                CHANNEL_ID, "Incoming delivery orders", NotificationManager.IMPORTANCE_HIGH);
            channel.setDescription("Alerts for newly assigned Aquanic delivery orders");
            channel.enableVibration(true);
            channel.setVibrationPattern(new long[]{0, 700, 350, 700, 350, 1200});
            channel.setLockscreenVisibility(android.app.Notification.VISIBILITY_PUBLIC);
            manager.createNotificationChannel(channel);
        }

        Intent open = new Intent(this, MainActivity.class);
        open.putExtra("order_id", orderId == null ? "" : orderId);
        open.addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP | Intent.FLAG_ACTIVITY_SINGLE_TOP);
        PendingIntent content = PendingIntent.getActivity(this, orderId == null ? 1 : orderId.hashCode(),
            open, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);

        NotificationCompat.Builder builder = new NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(getApplicationInfo().icon)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(new NotificationCompat.BigTextStyle().bigText(text))
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setVibrate(new long[]{0, 700, 350, 700, 350, 1200})
            .setAutoCancel(true)
            .setContentIntent(content);
        try {
            NotificationManagerCompat.from(this).notify(orderId == null ? 1001 : orderId.hashCode(), builder.build());
        } catch (SecurityException e) {
            Log.w("AquanicFCM", "Notification permission not granted", e);
        }
    }
}
