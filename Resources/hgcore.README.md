# hgcore.js 放这里

构建前把 GuoDuo（https://github.com/81199000/GuoDuo，GPL-3.0）的
`HongGuo/Resources/hgcore.js`（约 324KB）放到本目录，文件名保持
`hgcore.js`，再跑 `../build.sh`。

这个文件没有随本目录一起交付，原因见上级 README「许可证与交付说明」。
没有它插件能注册、能打开页面，但所有取源请求都会明确报错提示缺文件。
