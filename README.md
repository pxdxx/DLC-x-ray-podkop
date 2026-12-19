# DLS-podkop

Дополнение к [podkop](https://github.com/itdoginfo/podkop) для OpenWrt. Пускает через Xray те ссылки `vless://`, с которыми не справляется sing-box. Неофициальный проект, с авторами podkop не связан.

> **Проверено** на одном роутере: RouteRich 24.10.5 (OpenWrt 24.10, aarch64), podkop 0.7.14, sing-box 1.12.22, Xray 25.1.30. Серверы gRPC со своим путём работают. Работа WebSocket на роутере пока не подтверждена.

## Кому это нужно

Ссылка работает в Happ или v2rayNG, а в podkop показывает `N/A`, и при этом она одного из двух видов:

- **gRPC со своим путём** (`type=grpc`, `serviceName` начинается с `/`). sing-box умеет обращаться только по пути `/имя/Tun`.
- **WebSocket** (`type=ws`). Иногда помогает фрагментация TLS, которую podkop не включает.

Остальные ссылки по-прежнему обрабатывает sing-box. URLTest, списки и настройки podkop не меняются.

## Установка

Нужны установленный podkop и около 30 МБ свободного места. Интернет может пропасть примерно на минуту, пока podkop перезапускается.

```sh
wget -O /tmp/podkop-xray.sh https://raw.githubusercontent.com/pxdxx/DLC-x-ray-podkop/main/install.sh && sh /tmp/podkop-xray.sh
```

Установщик ставит `xray-core` из репозиториев роутера, сохраняет копию файлов podkop и добавляет в них несколько строк. Если версия podkop не подходит, он остановится и ничего в podkop не изменит.

Настройки podkop (`/etc/config/podkop`: ссылки, списки, домены) установщик не меняет.

После обновления podkop запустите установку ещё раз.

## Команды

| Команда | Что делает |
|---|---|
| `podkop-xray test` | Проверяет серверы, которые идут через Xray |
| `podkop-xray log` | Показывает журнал Xray |
| `podkop-xray uninstall` | Возвращает исходный podkop (`xray-core` остаётся) |

Фрагментация TLS включена по умолчанию. Отключить:

```sh
uci set podkop.settings.xray_fragment=0
uci commit podkop
/etc/init.d/podkop restart
```

## Как это работает

```
sing-box → SOCKS 127.0.0.1:10801+ → Xray → сервер
```

Для каждой подходящей ссылки создаются локальный SOCKS-порт и подключение в Xray. Конфиг лежит в `/tmp/podkop-xray/config.json`. В нём ключи от VPN, не публикуйте его.

## Лицензия

GPL-2.0, как у podkop.
