.PHONY: help test test-xunguang test-zheye app app-xunguang app-zheye app-lueying install install-xunguang install-zheye install-lueying audit clean

help:
	@echo "mac-light-suite (光影三件套：寻光 · 折页 · 掠影)"
	@echo ""
	@echo "常用命令："
	@echo "  make test              运行全部单元测试 (寻光 + 折页)"
	@echo "  make app               编译并打包全部三个 .app（不安装到 /Applications）"
	@echo "  make install           编译并安装全部三个 .app 到 /Applications/"
	@echo "  make audit             运行开源发布前合规与隐私自检"
	@echo "  make clean             清理全部编译产物 (.build / build / dist)"
	@echo ""
	@echo "单应用目标："
	@echo "  make app-xunguang      make install-xunguang      (寻光)"
	@echo "  make app-zheye         make install-zheye         (折页)"
	@echo "  make app-lueying       make install-lueying       (掠影)"
	@echo ""
	@echo "自定义签名证书：CODESIGN_IDENTITY='Your Cert Name' make app"

test: test-xunguang test-zheye

test-xunguang:
	@echo "==> [1/2] 测试 寻光 (FindFastTests)"
	$(MAKE) -C apps/xunguang test

test-zheye:
	@echo "==> [2/2] 测试 折页 (TabExplorerTests)"
	$(MAKE) -C apps/zheye test

app: app-xunguang app-zheye app-lueying
	@echo ""
	@echo "==> 全部构建完成："
	@echo "    apps/xunguang/dist/寻光.app"
	@echo "    apps/zheye/dist/折页.app"
	@echo "    apps/lueying/dist/掠影.app"

app-xunguang:
	@echo "==> 构建 寻光.app"
	$(MAKE) -C apps/xunguang app

app-zheye:
	@echo "==> 构建 折页.app"
	$(MAKE) -C apps/zheye app

app-lueying:
	@echo "==> 构建 掠影.app"
	bash apps/lueying/build.sh --no-install

install: install-xunguang install-zheye install-lueying
	@echo "==> 全部安装完成：/Applications/{寻光,折页,掠影}.app"

install-xunguang:
	$(MAKE) -C apps/xunguang install

install-zheye:
	$(MAKE) -C apps/zheye install

install-lueying:
	bash apps/lueying/build.sh

audit:
	bash scripts/audit-open-source.sh

clean:
	$(MAKE) -C apps/xunguang clean
	$(MAKE) -C apps/zheye clean
	rm -rf apps/lueying/build apps/lueying/dist
	@echo "==> 清理完成"
