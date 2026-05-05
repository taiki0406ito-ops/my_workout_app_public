module.exports = {
  root: true,
  env: {
    es6: true,
    node: true,
  },

  extends: [
    "eslint:recommended",
    "plugin:import/errors",
    "plugin:import/warnings",
    "plugin:import/typescript",
    "google",
    "plugin:@typescript-eslint/recommended",
  ],

  parser: "@typescript-eslint/parser",

  parserOptions: {
    // ✅ ここが重要：functions/.eslintrc.cjs がある場所を基準に tsconfig を解決する
    tsconfigRootDir: __dirname,

    // ✅ project も functions 内の tsconfig を参照できる（カレントがルートでもOKになる）
    project: [
      "./tsconfig.json",
      "./tsconfig.dev.json",
    ],

    sourceType: "module",
  },

  ignorePatterns: [
    "/lib/**/*", // Ignore built files.
    "/generated/**/*", // Ignore generated files.
  ],

  plugins: [
    "@typescript-eslint",
    "import",
  ],

  rules: {
    "quotes": ["error", "double"],
    "import/no-unresolved": 0,
    "indent": ["error", 2],
    "max-len": ["error", {"code": 120}], // 80→120に緩和
    "require-jsdoc": "off", // JSDoc必須を無効化
    "@typescript-eslint/no-explicit-any": "warn", // エラー→警告
    "no-case-declarations": "off", // case文制約を無効化
    "@typescript-eslint/no-unused-vars": ["error", {
      "argsIgnorePattern": "^_", // _で始まる引数は無視
    }],
  },
};
