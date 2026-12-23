/**
 * 两步验证密码页（M2）。提交后由 authState 驱动（ready → 主界面）。
 * 敏感信息：密码与 hint 不打日志。
 */
import { AuthService } from '../core/AuthService';
import { AuthUi } from './AuthUi';

@Entry
@Component
struct PasswordPage {
  /** F20：主题代次（ThemeStore.setMode 自增）；build 里按奇偶切换分支强制整页重挂载 */
  @StorageLink('uiThemeRev') themeRev: number = 0;

  @State passwordText: string = '';
  @State submitting: boolean = false;
  @State errorText: string = '';
  @State passwordHint: string = '';

  aboutToAppear(): void {
    // getRawState() 已是 authorizationState 内层对象（对齐 VerifyCode 修复）
    const state: Record<string, Object> = AuthService.getInstance().getRawState();
    const hintObj: Object | undefined = state['password_hint'];
    if (typeof hintObj === 'string' && (hintObj as string).length > 0) {
      this.passwordHint = `密码提示：${hintObj as string}`;
    }
  }

  private submit(): void {
    if (this.passwordText.length === 0) {
      this.errorText = '请输入两步验证密码';
      return;
    }
    this.submitting = true;
    this.errorText = '';
    AuthService.getInstance().requestPassword(this.passwordText)
      .then((): void => {
        this.submitting = false;
        // ready → Index 路由回主界面
      })
      .catch((err: Error): void => {
        this.submitting = false;
        this.errorText = `验证失败: ${err.message}`;
        this.passwordText = '';
      });
  }

  build() {
    Column() {
      if (this.themeRev % 2 === 0) {
        this.pageRoot()
      } else {
        this.pageRoot()
      }
    }
      .width('100%')
      .height('100%')
      // F38：页面底上移到根（整窗 windowBg 平铺）——背景涂限宽内层会两侧露底
      .backgroundColor(AuthUi.CARD_BG)
  }

  @Builder
  pageRoot() {
    Column({ space: 16 }) {
      Text('两步验证')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(AuthUi.TEXT_PRIMARY)
      if (this.passwordHint.length > 0) {
        Text(this.passwordHint).fontSize(13).fontColor(AuthUi.TEXT_SECONDARY)
      }

      TextInput({ text: this.passwordText, placeholder: '两步验证密码' })
          .placeholderColor(AuthUi.TEXT_SECONDARY)
          .border({ width: 1, color: AuthUi.INPUT_BORDER })
        .type(InputType.Password)
        .enterKeyType(EnterKeyType.Done)
        .onSubmit((enterKey: EnterKeyType): void => {
          this.submit();
        })
        .height(AuthUi.INPUT_HEIGHT)
        .backgroundColor(AuthUi.INPUT_BG)
        .fontColor(AuthUi.TEXT_PRIMARY)
        .onChange((value: string): void => {
          this.passwordText = value;
        })

      if (this.errorText.length > 0) {
        Text(this.errorText).fontSize(13).fontColor(AuthUi.TEXT_ERROR)
      }

      Button(this.submitting ? '验证中…' : '验证密码')
        .width('100%')
        .height(44)
        .backgroundColor(this.submitting ? AuthUi.ACCENT_DISABLED : AuthUi.ACCENT)
        .enabled(!this.submitting)
        .onClick((): void => {
          this.submit();
        })
    }
    .width('100%').constraintSize({ maxWidth: AuthUi.CARD_MAX_WIDTH })
    .padding(24)
    .borderRadius(12)
    .backgroundColor(Color.Transparent)
    .justifyContent(FlexAlign.Center)
    .height('100%')
  }
}
