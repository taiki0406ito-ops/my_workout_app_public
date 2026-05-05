import {getFirestore, Timestamp} from "firebase-admin/firestore";
import {HttpsError} from "firebase-functions/v2/https";
import * as crypto from "crypto";

export class IPRateLimiter {
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  static async checkIPRateLimit(
    req: any,
    maxRequestsPerHour = 100
  ): Promise<void> {
    const db = getFirestore();

    const rawReq = req.rawRequest ?? req;
    const ip = rawReq.headers?.["x-forwarded-for"] ||
               rawReq.headers?.["fastly-client-ip"] ||
               rawReq.ip ||
               "unknown";

    if (ip === "unknown") return;

    const now = Date.now();
    const hourAgo = Timestamp.fromMillis(now - 3600000);
    const ipLimitRef = db.collection("ipRateLimits").doc(this.hashIP(ip));

    await db.runTransaction(async (tx) => {
      const doc = await tx.get(ipLimitRef);

      if (doc.exists) {
        const data = doc.data();
        const requests = data?.requests || [];

        const recentRequests = requests.filter(
          (ts: Timestamp) => ts.toMillis() > hourAgo.toMillis()
        );

        if (recentRequests.length >= maxRequestsPerHour) {
          throw new HttpsError(
            "resource-exhausted",
            "このIPアドレスからのリクエストが多すぎます"
          );
        }

        recentRequests.push(Timestamp.now());
        tx.set(ipLimitRef, {
          ip: this.hashIP(ip),
          requests: recentRequests,
          lastRequest: Timestamp.now(),
        });
      } else {
        tx.set(ipLimitRef, {
          ip: this.hashIP(ip),
          requests: [Timestamp.now()],
          lastRequest: Timestamp.now(),
        });
      }
    });
  }

  private static hashIP(ip: string): string {
    return crypto.createHash("sha256").update(ip).digest("hex").slice(0, 32);
  }
}
