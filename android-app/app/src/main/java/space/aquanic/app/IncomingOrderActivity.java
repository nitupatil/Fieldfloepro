package space.aquanic.app;

import android.app.Activity;
import android.content.Intent;
import android.media.Ringtone;
import android.media.RingtoneManager;
import android.net.Uri;
import android.os.Bundle;
import android.os.CountDownTimer;
import android.view.Gravity;
import android.view.WindowManager;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;

public class IncomingOrderActivity extends Activity {
    private Ringtone ringtone;
    private CountDownTimer timer;
    private String orderId="";
    private int dp(float n){return (int)(n*getResources().getDisplayMetrics().density+0.5f);}
    private GradientDrawable bg(int color,int radius){GradientDrawable d=new GradientDrawable();d.setColor(color);d.setCornerRadius(dp(radius));return d;}
    private TextView text(String s,int size,int color,boolean bold){TextView t=new TextView(this);t.setText(s);t.setTextSize(size);t.setTextColor(color);if(bold)t.setTypeface(Typeface.DEFAULT,Typeface.BOLD);return t;}
    @Override protected void onCreate(Bundle b){
        super.onCreate(b);
        if(android.os.Build.VERSION.SDK_INT>=27){setShowWhenLocked(true);setTurnScreenOn(true);}
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON|WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED|WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON|WindowManager.LayoutParams.FLAG_DISMISS_KEYGUARD);
        getWindow().setStatusBarColor(Color.rgb(8,27,48));getWindow().setNavigationBarColor(Color.rgb(8,27,48));
        orderId=getIntent().getStringExtra("order_id");if(orderId==null)orderId="";
        startRingtone();
        LinearLayout root=new LinearLayout(this);root.setOrientation(LinearLayout.VERTICAL);root.setGravity(Gravity.CENTER_HORIZONTAL);root.setPadding(dp(24),dp(28),dp(24),dp(24));root.setBackgroundColor(Color.rgb(8,27,48));
        TextView brand=text("AQUANIC DELIVERY",14,Color.rgb(151,202,255),true);brand.setLetterSpacing(0.16f);root.addView(brand);
        TextView title=text("New order request",30,Color.WHITE,true);title.setGravity(Gravity.CENTER);LinearLayout.LayoutParams tp=new LinearLayout.LayoutParams(-1,-2);tp.topMargin=dp(34);root.addView(title,tp);
        TextView sub=text("Please respond before the timer ends",14,Color.rgb(187,203,220),false);sub.setGravity(Gravity.CENTER);LinearLayout.LayoutParams sp=new LinearLayout.LayoutParams(-1,-2);sp.topMargin=dp(8);root.addView(sub,sp);
        LinearLayout card=new LinearLayout(this);card.setOrientation(LinearLayout.VERTICAL);card.setPadding(dp(20),dp(20),dp(20),dp(20));card.setBackground(bg(Color.WHITE,24));LinearLayout.LayoutParams cp=new LinearLayout.LayoutParams(-1,0,1);cp.topMargin=dp(28);cp.bottomMargin=dp(24);root.addView(card,cp);
        TextView order=text("#"+orderId,15,Color.rgb(46,98,247),true);card.addView(order);
        addLine(card,"CUSTOMER",getIntent().getStringExtra("customer_name"));
        addLine(card,"PHONE",getIntent().getStringExtra("customer_phone"));
        addLine(card,"DELIVERY ADDRESS",getIntent().getStringExtra("address"));
        String floor=getIntent().getStringExtra("floor_number");String lift=getIntent().getStringExtra("lift_available");
        addLine(card,"FLOOR / LIFT",(floor==null||floor.isEmpty()?"—":floor)+" / "+("true".equalsIgnoreCase(lift)?"Lift available":"No lift"));
        TextView amount=text("₹"+(getIntent().getStringExtra("total_amount")==null?"0":getIntent().getStringExtra("total_amount")),34,Color.rgb(15,30,50),true);LinearLayout.LayoutParams ap=new LinearLayout.LayoutParams(-1,-2);ap.topMargin=dp(20);card.addView(amount,ap);
        TextView countdown=text("Respond in 30 seconds",16,Color.rgb(46,98,247),true);countdown.setGravity(Gravity.CENTER);root.addView(countdown);
        Button accept=new Button(this);accept.setText("ACCEPT ORDER");accept.setTextColor(Color.WHITE);accept.setTextSize(17);accept.setAllCaps(false);accept.setBackground(bg(Color.rgb(16,185,129),16));LinearLayout.LayoutParams bp=new LinearLayout.LayoutParams(-1,dp(60));bp.topMargin=dp(16);root.addView(accept,bp);
        Button reject=new Button(this);reject.setText("Dismiss alert");reject.setTextColor(Color.WHITE);reject.setTextSize(15);reject.setAllCaps(false);reject.setBackground(bg(Color.rgb(55,72,94),16));LinearLayout.LayoutParams rp=new LinearLayout.LayoutParams(-1,dp(54));rp.topMargin=dp(10);root.addView(reject,rp);
        accept.setOnClickListener(v->{stopAlert();Intent i=new Intent(this,MainActivity.class);i.putExtra("order_id",orderId);i.putExtra("open_delivery_order",true);i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK|Intent.FLAG_ACTIVITY_CLEAR_TOP|Intent.FLAG_ACTIVITY_SINGLE_TOP);startActivity(i);finish();});
        reject.setOnClickListener(v->{stopAlert();finish();});
        setContentView(root);
        timer=new CountDownTimer(30000,1000){public void onTick(long ms){countdown.setText("Respond in "+(ms/1000)+" seconds");}public void onFinish(){stopAlert();finish();}}.start();
    }
    private void addLine(LinearLayout card,String label,String value){TextView l=text(label,10,Color.rgb(111,128,151),true);LinearLayout.LayoutParams lp=new LinearLayout.LayoutParams(-1,-2);lp.topMargin=dp(18);card.addView(l,lp);TextView v=text(value==null||value.trim().isEmpty()?"Not provided":value,16,Color.rgb(20,32,52),true);LinearLayout.LayoutParams vp=new LinearLayout.LayoutParams(-1,-2);vp.topMargin=dp(4);card.addView(v,vp);}
    private void startRingtone(){try{Uri uri=RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE);if(uri==null)uri=RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION);ringtone=RingtoneManager.getRingtone(this,uri);if(ringtone!=null){if(android.os.Build.VERSION.SDK_INT>=28)ringtone.setLooping(true);ringtone.play();}}catch(Exception ignored){}}
    private void stopAlert(){try{if(timer!=null)timer.cancel();if(ringtone!=null&&ringtone.isPlaying())ringtone.stop();}catch(Exception ignored){}}
    @Override protected void onDestroy(){stopAlert();super.onDestroy();}
    @Override public void onBackPressed(){stopAlert();super.onBackPressed();}
}