import {HttpsError} from "firebase-functions/v2/https";

export class InputValidator {
  // UIDの厳密な検証
  static validateUid(uid: string, fieldName: string): string {
    const trimmed = String(uid).trim();

    // Firebase Auth UIDの形式チェック
    if (!/^[a-zA-Z0-9]{20,128}$/.test(trimmed)) {
      throw new HttpsError("invalid-argument", `${fieldName} format is invalid`);
    }

    // SQLインジェクション的な文字列の検出
    if (/['";\\]/.test(trimmed)) {
      throw new HttpsError("invalid-argument", `${fieldName} contains invalid characters`);
    }

    return trimmed;
  }

  // XSS対策のためのサニタイゼーション
  static sanitizeString(str: string, maxLength = 100): string {
    return String(str)
      .trim()
      .slice(0, maxLength)
      .replace(/[<>]/g, ""); // HTMLタグ除去
  }

  // リクエストの発信元チェック
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  static validateOrigin(_req: any): void {
  // モバイルアプリはoriginヘッダーを送らないためスキップ
  // Web版がある場合のみ有効化する
    return;
  }
}
