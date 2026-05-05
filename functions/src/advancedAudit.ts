import {getFirestore, Timestamp} from "firebase-admin/firestore";

// ❌ この行を削除
// const db = getFirestore();

export class SecurityAuditor {
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  static async logDetailedEvent(
    eventType: string,
    uid: string,
    details: Record<string, any>,
    severity: "low" | "medium" | "high" = "low"
  ): Promise<void> {
    const db = getFirestore(); // ✅ メソッドの先頭に移動
    const logRef = db.collection("auditLogs").doc();

    await logRef.set({
      eventType,
      uid,
      details,
      severity,
      timestamp: Timestamp.now(),
      serverTimestamp: new Date().toISOString(),
    });

    if (severity === "high") {
      console.error(`🚨 HIGH SEVERITY: ${eventType}`, {uid, details});
    }
  }

  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  static async generateSecurityReport(hours = 24): Promise<any> {
    const db = getFirestore(); // ✅ メソッドの先頭に移動
    const cutoff = Timestamp.fromMillis(Date.now() - hours * 3600000);

    const [failedRequests, suspiciousUsers, rateLimitHits] = await Promise.all([
      db.collection("securityLogs")
        .where("timestamp", ">=", cutoff)
        .where("details.success", "==", false)
        .get(),
      db.collection("suspiciousUsers")
        .where("lastFlaggedAt", ">=", cutoff)
        .get(),
      db.collection("rateLimits")
        .where("lastAttempt", ">=", cutoff)
        .get(),
    ]);

    return {
      period: `過去${hours}時間`,
      failedRequestsCount: failedRequests.size,
      suspiciousUsersCount: suspiciousUsers.size,
      rateLimitHitsCount: rateLimitHits.size,
      timestamp: Timestamp.now(),
    };
  }
}
