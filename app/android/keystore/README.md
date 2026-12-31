# 测试签名

仓库是公开的，所以签名密钥不放进仓库。`.gitignore` 已经把这个目录下的密钥文件排除在外。

## 两种签名

| 情况 | 自动构建怎么签名 | 对安装的影响 |
| --- | --- | --- |
| 仓库里配置了密钥 `ANDROID_KEYSTORE_BASE64` | 用这把固定的测试密钥 | 新包可以直接覆盖安装旧包，应用里的数据保留 |
| 没有配置 | 用构建机临时生成的调试签名，每次都不同 | 装新包前要先卸载旧包，应用里的数据随之清除 |

每次构建的页面摘要里会写明这次用的是哪一种。

## 配置固定签名

本机这个目录下有两个文件，都没有进仓库：

- `sport-test.jks`：测试密钥，密码 `sport-test`，别名 `sport-test`。
- `sport-test.jks.base64.txt`：同一个密钥转成的一行文本。

在 GitHub 仓库页面打开 Settings → Secrets and variables → Actions → New repository secret，名称填 `ANDROID_KEYSTORE_BASE64`，内容粘贴 `sport-test.jks.base64.txt` 里的整行文本。之后的构建就会用固定签名。

如果换用自己生成的密钥，别名仍用 `sport-test`，再加一个名为 `ANDROID_KEYSTORE_PASSWORD` 的密钥存放密码。

## 注意

- 这把密钥只用于测试包，不能用于正式发布。上架或对外分发前要另外生成密钥。
- 拿到这把密钥的人可以做出能覆盖安装本应用的安装包，所以不要把这两个文件发到公开的地方。
