# Z92 direct printing for YesInvoice

The existing YesInvoice PDF capture in `app/src/main/assets/mfix_extension_interceptor.js` is retained. The MFIX print button still asks YesInvoice to generate its own 80mm PDF. On Android, the existing print handler now checks the local MFIX Z92 Direct Printer helper at `http://127.0.0.1:4010/health` and submits the captured PDF to `/print` as `{ pdfBase64 }`. If the helper is not running, the existing RawBT path remains available. ChromeOS printing is unchanged.

The direct-print helper must be running on the same Z92 device. This change does not modify WhatsApp or port 4002.
