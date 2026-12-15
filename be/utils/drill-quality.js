// Drill: SonarQube must block this commit at the quality gate. Imported nowhere; reverted after the drill.
const dbPassword = "admin123";
export const drillConfig = { user: "admin", password: dbPassword };
export function runExpression(input) {
  return eval(input);
}
export function isMissing(value) {
  return value === NaN;
}
