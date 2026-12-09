const crypto = require("crypto");
const fs = require("fs");
const path = require("path");
const { Transform } = require("stream");
const { pipeline } = require("stream/promises");

async function createPart(directory) {
  const partPath = path.join(directory, `.ismart-${crypto.randomUUID()}.part`);
  return { partPath, handle: await fs.promises.open(partPath, "wx") };
}

async function validateLanSaveDirectory(directory) {
  // On Windows mkdir("D:\\", { recursive: true }) can fail with EPERM even
  // though the volume root already exists. Check existing directories first.
  try {
    const stats = await fs.promises.stat(directory);
    if (!stats.isDirectory()) {
      const error = new Error("ENOTDIR");
      error.code = "ENOTDIR";
      throw error;
    }
  } catch (error) {
    if (error.code !== "ENOENT") throw error;
    await fs.promises.mkdir(directory, { recursive: true });
  }
  const { partPath, handle } = await createPart(directory);
  try {
    await handle.close();
  } finally {
    await fs.promises.unlink(partPath);
  }
}

function uploadError(code) {
  const error = new Error(code);
  error.code = code;
  return error;
}

function describeLanReceiveError(error, language) {
  const english = language === "en";
  switch (error?.code) {
    case "EPERM":
    case "EACCES":
    case "EROFS":
      return english
        ? "The receiving device cannot write to the selected folder. Choose a folder you can write to."
        : "الجهاز المستلم لا يستطيع الكتابة في المجلد المختار. اختر مجلدًا يمكنك الحفظ فيه.";
    case "ENOSPC":
    case "EDQUOT":
      return english
        ? "There is not enough free space on the receiving drive. Choose another drive."
        : "مساحة القرص المستلم غير كافية. اختر بارتيشن تاني فيه مساحة كافية.";
    case "ENOENT":
    case "ENOTDIR":
      return english
        ? "The selected save location is unavailable. Check the drive or choose another folder."
        : "مكان الحفظ المختار غير متاح. تأكد إن القرص متصل أو اختر مجلدًا آخر.";
    case "EISDIR":
    case "ENAMETOOLONG":
    case "EINVAL":
      return english
        ? "The file cannot be saved with this name in the selected folder. Try a shorter name or another folder."
        : "تعذّر حفظ الملف بالاسم ده في المجلد المختار. جرّب اسمًا أقصر أو مجلدًا آخر.";
    case "LAN_UPLOAD_INCOMPLETE":
    case "ECONNRESET":
    case "ERR_STREAM_PREMATURE_CLOSE":
      return english
        ? "The connection ended before the file arrived in full. Send the file again."
        : "الاتصال اتقطع قبل ما الملف يوصل كامل. أرسل الملف مرة تانية.";
    case "LAN_UPLOAD_SIZE":
      return english
        ? "The received file size does not match the transfer request."
        : "حجم الملف المستلم لا يطابق الحجم في طلب النقل.";
    default:
      return english
        ? "The receiving device could not save the file. Check the selected folder and try again."
        : "تعذّر حفظ الملف على الجهاز المستلم. تأكد من المجلد المختار وحاول مرة تانية.";
  }
}

async function publishPart(partPath, requestedPath) {
  const parsed = path.parse(requestedPath);
  for (let index = 0; ; index++) {
    const outputPath = index === 0
      ? requestedPath
      : path.join(parsed.dir, `${parsed.name} (${index})${parsed.ext}`);
    try {
      try {
        await fs.promises.link(partPath, outputPath);
      } catch (error) {
        // Some volumes, including FAT/exFAT, do not support hard links.
        if (!["ENOSYS", "ENOTSUP", "EOPNOTSUPP", "EPERM", "EXDEV"].includes(error.code)) {
          throw error;
        }
        await fs.promises.copyFile(partPath, outputPath, fs.constants.COPYFILE_EXCL);
      }
      return outputPath;
    } catch (error) {
      if (error.code !== "EEXIST") throw error;
    }
  }
}

async function receiveLanFile(request, { outputPath, expectedBytes, onProgress }) {
  // Stage beside the final file so that the selected drive owns the entire write.
  const { handle, partPath } = await createPart(path.dirname(outputPath));
  let receivedBytes = 0;
  const count = new Transform({
    transform(chunk, _encoding, callback) {
      receivedBytes += chunk.length;
      if (expectedBytes !== null && receivedBytes > expectedBytes) {
        callback(uploadError("LAN_UPLOAD_SIZE"));
        return;
      }
      onProgress?.(receivedBytes);
      callback(null, chunk);
    },
    flush(callback) {
      callback(
        expectedBytes !== null && receivedBytes !== expectedBytes
          ? uploadError("LAN_UPLOAD_INCOMPLETE")
          : null,
      );
    },
  });
  try {
    // Pipeline the incoming HTTP body as a source so premature disconnects and
    // write failures reject promptly and the partial file can be removed.
    await pipeline(
      request,
      count,
      handle.createWriteStream(),
    );
    return { outputPath: await publishPart(partPath, outputPath), receivedBytes };
  } finally {
    await handle.close().catch(() => {});
    await fs.promises.unlink(partPath).catch(() => {});
  }
}

module.exports = { describeLanReceiveError, receiveLanFile, validateLanSaveDirectory };
