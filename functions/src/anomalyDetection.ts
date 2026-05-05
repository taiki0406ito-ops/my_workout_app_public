import {getFirestore, Timestamp} from "firebase-admin/firestore";
import {HttpsError} from "firebase-functions/v2/https";

// ❌ この行を削除
// const db = getFirestore();

export class AnomalyDetector {
  static async detectSpamBehavior(
    uid: string,
    action: string,
    threshold = 10,
    windowMinutes = 5
  ): Promise<void> {
    const db = getFirestore(); // ✅ メソッドの先頭に移動
    const now = Date.now();
    const windowMs = windowMinutes * 60 * 1000;
    const cutoff = Timestamp.fromMillis(now - windowMs);

    const recentActions = await db.collection("securityLogs")
      .where("uid", "==", uid)
      .where("eventType", "==", action)
      .where("timestamp", ">=", cutoff)
      .get();

    if (recentActions.size >= threshold) {
      await this.flagSuspiciousUser(uid, "spam_behavior", {
        action,
        count: recentActions.size,
        window: `${windowMinutes}分`,
      });
      throw new HttpsError(
        "permission-denied",
        "不正な操作パターンが検出されました。一時的にアクセスが制限されています。"
      );
    }
  }

  static async detectAbnormalPattern(uid: string): Promise<void> {
    const db = getFirestore(); // ✅ メソッドの先頭に移動
    const hour = new Date().getHours();

    if (hour >= 2 && hour < 5) {
      const recentNightActivity = await db.collection("securityLogs")
        .where("uid", "==", uid)
        .where("timestamp", ">=", Timestamp.fromMillis(Date.now() - 3600000))
        .get();

      if (recentNightActivity.size > 20) {
        await this.flagSuspiciousUser(uid, "abnormal_time_pattern", {
          hour,
          activityCount: recentNightActivity.size,
        });
      }
    }
  }

  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  private static async flagSuspiciousUser(
    uid: string,
    reason: string,
    details: Record<string, any>
  ): Promise<void> {
    const db = getFirestore(); // ✅ メソッドの先頭に移動
    const flagRef = db.collection("suspiciousUsers").doc(uid);
    const flagSnap = await flagRef.get();
    const currentFlags = flagSnap.exists ? (flagSnap.data()?.flags || 0) : 0;

    await flagRef.set({
      uid,
      flags: currentFlags + 1,
      lastFlagReason: reason,
      lastFlagDetails: details,
      lastFlaggedAt: Timestamp.now(),
      autoSuspended: currentFlags + 1 >= 3,
    }, {merge: true});

    console.warn(`🚨 ユーザーをフラグ: ${uid}, 理由: ${reason}`);
  }

  static async checkUserSuspension(uid: string): Promise<void> {
    const db = getFirestore(); // ✅ メソッドの先頭に移動
    const suspicionDoc = await db.collection("suspiciousUsers").doc(uid).get();

    if (suspicionDoc.exists && suspicionDoc.data()?.autoSuspended) {
      throw new HttpsError(
        "permission-denied",
        "アカウントが一時停止されています。サポートにお問い合わせください。"
      );
    }
  }
}
