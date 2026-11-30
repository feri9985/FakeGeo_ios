# FakeGeo برای iOS

نسخه‌ی آزمایشی: انتخاب نقطه روی نقشه، Teleport و Stop. فقط روی گوشی خودتان استفاده کنید؛
بعضی اپ‌ها تغییر مکان را ممنوع کرده‌اند و ممکن است حساب را محدود کنند.

## پیش‌نیازها
- iOS 17.4 به بالا (هدف تست: iPhone 11 Pro Max با iOS 18.7.8)
- Developer Mode روشن: Settings ▸ Privacy & Security ▸ Developer Mode
- اپ **LocalDevVPN** از App Store
- **SideStore** برای امضا و نصب (با اپل آیدی رایگان هر ۷ روز Refresh)
- **pairing file**: در iloader ▸ **Manage Pairing File** ▸ **Export** (فایل `pairingFile.plist`)

## نصب
1. از بخش [Releases](../../releases/latest) فایل `FakeGeo.ipa` را دانلود کنید.
2. در SideStore دکمه‌ی **+** را بزنید و فایل را انتخاب کنید.
3. Wi-Fi را روشن و LocalDevVPN را وصل کنید.
4. FakeGeo ▸ دکمه‌ی چرخ‌دنده ▸ **Import pairing file** ▸ **Test connection**.
5. روی نقشه بزنید و **Teleport**. برای برگشت **Stop**.

بار اول (و بعد از هر ریستارت گوشی) اپ فایل Developer Disk Image را آماده و mount می‌کند و اینترنت لازم است.
اپ را از Recent نبندید؛ مکان جعلی فقط تا وقتی اتصال باز است می‌ماند.

pairing file مثل رمز است. آن را در این ریپو یا هیچ جای عمومی آپلود نکنید.

## ساخت
هر push در GitHub Actions فایل IPA بدون امضا می‌سازد. build از شاخه‌ی `main` در Releases هم منتشر می‌شود.

## اجزای دیگر
- اتصال به سرویس توسعه‌دهنده: [jkcoxson/idevice](https://github.com/jkcoxson/idevice) (MIT)
- Developer Disk Image: [doronz88/DeveloperDiskImage](https://github.com/doronz88/DeveloperDiskImage)
