import { common } from '@kit.AbilityKit';
import { fileIo, fileShare, picker } from '@kit.CoreFileKit';

/** Where journals, screenshots and generated decks live inside the app sandbox. */
export function sessionRoot(context: common.UIAbilityContext): string {
  return `${context.filesDir}/sessions`;
}

/** Document exports live in the sandbox first, then are copied through a URI. */
export function exportRoot(context: common.UIAbilityContext): string {
  return `${context.filesDir}/exports`;
}

export function ensureDirectory(path: string): void {
  try {
    fileIo.mkdirSync(path);
  } catch (error) {
    // Already exists is the normal case.
  }
}

/** Ask the user for an output folder and keep access across restarts. */
export async function chooseOutputFolder(context: common.UIAbilityContext): Promise<string> {
  const documentPicker = new picker.DocumentViewPicker(context);
  const options = new picker.DocumentSelectOptions();
  options.selectMode = picker.DocumentSelectMode.FOLDER;
  options.maxSelectNumber = 1;
  const uris: string[] = await documentPicker.select(options);
  if (uris.length === 0) {
    throw new Error('No folder selected');
  }
  try {
    const policy: fileShare.PolicyInfo = {
      uri: uris[0],
      operationMode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE
    };
    await fileShare.persistPermission([policy]);
  } catch (error) {
    // Picker access still works for this session; persistence is best-effort.
    console.error(`persistPermission failed: ${JSON.stringify(error)}`);
  }
  return uris[0];
}

/** Copy a sandbox file to a Picker-granted URI, so the user can find the PPTX. */
export function copyToUri(sourcePath: string, targetUri: string): void {
  const input = fileIo.openSync(sourcePath, fileIo.OpenMode.READ_ONLY);
  const buffer: ArrayBuffer = new ArrayBuffer(1024 * 1024);
  const output = fileIo.openSync(
    targetUri,
    fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC
  );
  try {
    let read: number = fileIo.readSync(input.fd, buffer);
    while (read > 0) {
      fileIo.writeSync(output.fd, buffer, { offset: 0, length: read });
      read = fileIo.readSync(input.fd, buffer);
    }
  } finally {
    fileIo.closeSync(input);
    fileIo.closeSync(output);
  }
}

/** Ask for the final file URI; default directory comes from the chosen folder. */
export async function saveAsUri(
  context: common.UIAbilityContext,
  folderUri: string,
  filename: string
): Promise<string> {
  const documentPicker = new picker.DocumentViewPicker(context);
  const options = new picker.DocumentSaveOptions();
  options.defaultFilePathUri = folderUri;
  options.newFileNames = [filename];
  options.fileSuffixChoices = ['.pptx'];
  const uris: string[] = await documentPicker.save(options);
  if (uris.length === 0) {
    throw new Error('No save target selected');
  }
  return uris[0];
}

/** Settings live in the sandbox so a UI restart keeps every choice. */
export function readSettings(context: common.UIAbilityContext): string {
  const path: string = `${context.filesDir}/settings.json`;
  try {
    return fileIo.readTextSync(path);
  } catch (error) {
    return '';
  }
}

export function writeSettings(context: common.UIAbilityContext, json: string): void {
  const path: string = `${context.filesDir}/settings.json`;
  try {
    const file = fileIo.openSync(
      path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC
    );
    try {
      fileIo.writeSync(file.fd, json);
    } finally {
      fileIo.closeSync(file);
    }
  } catch (error) {
    console.error(`settings save failed: ${JSON.stringify(error)}`);
  }
}
