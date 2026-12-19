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
import org.json.JSONObject;
import java.net.HttpURLConnection;
import java.net.URL;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;

public class DeliveryMessagingService extends FirebaseMessagingService {
    private static final String CHANNEL_ID = "delivery_orders";

    @Override public void onNewToken(String token) {
        super.onNewToken(token);
        getSharedPreferences("aquanic_delivery", MODE_PRIVATE).edit().putString("fcm_token", token).apply();
        String accessToken = getSharedPreferences("aquanic_delivery", MODE_PRIVATE).getString("access_token", "");
        if (!accessToken.isEmpty()) registerRefreshedToken(accessToken, token);
    }

    private void registerRefreshedToken(String accessToken, String token) {
        new Thread(() -> {
            HttpURLConnection c = null;
            try {
                c = (HttpURLConnection)new URL("https://pldwrbjolcytodqedrqc.supabase.co/functions/v1/delivery-push").openConnection();
                c.setRequestMethod("POST"); c.setConnectTimeout(15000); c.setReadTimeout(15000); c.setDoOutput(true);
                c.setRequestProperty("Content-Type","application/json");
                c.setRequestProperty("Authorization","Bearer "+accessToken);
                c.setRequestProperty("apikey","sb_publishable_NvlCKo8LQFIi74V0FPgZ_Q_qT40YS77");
                JSONObject b=new JSONObject(); b.put("action","register-token"); b.put("fcm_token",token);
                b.put("device_label",Build.MANUFACTURER+" "+Build.MODEL);
                try(OutputStream o=c.getOutputStream()){o.write(b.toString().getBytes(StandardCharsets.UTF_8));}
                Log.i("AquanicFCM","Token refresh registration HTTP "+c.getResponseCode());
            } catch(Exception e){Log.e("AquanicFCM","Token refresh registration failed",e);}
            finally{if(c!=null)c.disconnect();}
        }).start();
    }

    @Override public void onMessageReceived(RemoteMessage message) {
        super.onMessageReceived(message);
        Map<String,String> d=message.getData();
        if(!"delivery_order_assigned".equals(d.get("type"))) return;
        String orderId=d.get("order_id");
        Intent incoming=new Intent(this,IncomingOrderActivity.class);
        incoming.putExtra("order_id",orderId);
        incoming.putExtra("customer_name",d.get("customer_name"));
        incoming.putExtra("customer_phone",d.get("customer_phone"));
        incoming.putExtra("address",d.get("address"));
        incoming.putExtra("floor_number",d.get("floor_number"));
        incoming.putExtra("lift_available",d.get("lift_available"));
        incoming.putExtra("total_amount",d.get("total_amount"));
        incoming.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK|Intent.FLAG_ACTIVITY_CLEAR_TOP);
        int id=orderId==null?1001:orderId.hashCode();
        PendingIntent full=PendingIntent.getActivity(this,id,incoming,PendingIntent.FLAG_UPDATE_CURRENT|PendingIntent.FLAG_IMMUTABLE);
        Intent open=new Intent(this,MainActivity.class);
        open.putExtra("order_id",orderId);
        open.addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP|Intent.FLAG_ACTIVITY_SINGLE_TOP);
        PendingIntent content=PendingIntent.getActivity(this,id+1,open,PendingIntent.FLAG_UPDATE_CURRENT|PendingIntent.FLAG_IMMUTABLE);
        NotificationManager manager=(NotificationManager)getSystemService(NOTIFICATION_SERVICE);
        if(Build.VERSION.SDK_INT>=26){
            NotificationChannel ch=new NotificationChannel(CHANNEL_ID,"Incoming delivery orders",NotificationManager.IMPORTANCE_HIGH);
            ch.setDescription("Full-screen alerts for new Aquanic delivery assignments");
            ch.enableVibration(true); ch.setVibrationPattern(new long[]{0,700,350,700,350,1200});
            ch.setLockscreenVisibility(android.app.Notification.VISIBILITY_PUBLIC);
            manager.createNotificationChannel(ch);
        }
        androidx.core.app.NotificationCompat.Builder b=new NotificationCompat.Builder(this,CHANNEL_ID)
            .setSmallIcon(getApplicationInfo().icon).setContentTitle("New delivery request")
            .setContentText("Order #"+orderId+" · "+(d.get("customer_name")==null?"Customer":d.get("customer_name"))+" · ₹"+(d.get("total_amount")==null?"0":d.get("total_amount")))
            .setCategory(NotificationCompat.CATEGORY_CALL).setPriority(NotificationCompat.PRIORITY_MAX)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC).setVibrate(new long[]{0,700,350,700,350,1200})
            .setFullScreenIntent(full,true).setContentIntent(content).setAutoCancel(true);
        try{NotificationManagerCompat.from(this).notify(id,b.build());}
        catch(SecurityException e){Log.w("AquanicFCM","Notification permission denied",e);}
        // Android may launch the full-screen activity automatically when the device is locked.
    }
}