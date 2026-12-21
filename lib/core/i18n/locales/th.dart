part of '../soty_l10n.dart';

/// Thai translations.
const Map<String, String> _th = {
  'Radio found on your network': 'พบวิทยุในเครือข่ายของคุณ',
  'Current channel': 'ช่องสัญญาณปัจจุบัน',
  'Find radio': 'ค้นหาวิทยุ',
  'File': 'ไฟล์',
  'Attach': 'แนบ',
  'Take photo': 'ถ่ายรูป',
  'Record video': 'อัดวิดีโอ',
  'Recording… {time}': 'กำลังบันทึก… {time}',
  'Save file': 'บันทึกไฟล์',
  'File saved to {path}': 'บันทึกไฟล์ไว้ที่ {path}',
  'Failed to save file': 'บันทึกไฟล์ไม่สำเร็จ',
  'File is too large (max {mb} MB)': 'ไฟล์ใหญ่เกินไป (สูงสุด {mb} MB)',
  'The sender is offline. The file will download when they return.':
      'ผู้ส่งออฟไลน์อยู่ ไฟล์จะดาวน์โหลดเมื่อผู้ส่งกลับมาออนไลน์',
  'Waiting for a group member to share this file':
      'กำลังรอสมาชิกในกลุ่มแชร์ไฟล์นี้',
  'Video saved to {path}': 'บันทึกวิดีโอไว้ที่ {path}',
  'Failed to save video': 'บันทึกวิดีโอไม่สำเร็จ',
  'Save video': 'บันทึกวิดีโอ',
  'Receiving': 'กำลังรับ',
  'Transfer cancelled': 'ยกเลิกการถ่ายโอนแล้ว',
  'Cancel transfer': 'ยกเลิกการถ่ายโอน',
  'Video is too large (max {mb} MB)': 'วิดีโอใหญ่เกินไป (สูงสุด {mb} MB)',
  'Unsupported video format': 'รูปแบบวิดีโอไม่รองรับ',
  'Video unavailable': 'วิดีโอไม่พร้อมใช้งาน',
  'Video': 'วิดีโอ',
  'Send': 'ส่ง',
  'You are no longer a member of this group.':
      'คุณไม่ได้เป็นสมาชิกของกลุ่มนี้อีกแล้ว',
  'You': 'คุณ',
  'Group info': 'ข้อมูลกลุ่ม',
  'Members': 'สมาชิก',
  'Admin': 'ผู้ดูแล',
  'Member': 'สมาชิก',
  'Add member': 'เพิ่มสมาชิก',
  'Remove member': 'ลบสมาชิก',
  'Make admin': 'ตั้งเป็นผู้ดูแล',
  'Remove admin': 'ถอดสิทธิ์ผู้ดูแล',
  'Only admins can change this group.':
      'เฉพาะผู้ดูแลเท่านั้นที่แก้ไขกลุ่มนี้ได้',
  '{actor} added {name}': '{actor} เพิ่ม {name}',
  '{actor} removed {name}': '{actor} ลบ {name}',
  '{actor} made {name} an admin': '{actor} ตั้งให้ {name} เป็นผู้ดูแล',
  '{actor} removed admin rights from {name}':
      '{actor} ถอดสิทธิ์ผู้ดูแลของ {name}',
  'Could not update the group.': 'อัปเดตกลุ่มไม่สำเร็จ',
  'Not sent ({n})': 'ยังไม่ได้ส่ง ({n})',
  'No connection — Soty will retry when the peer is reachable.':
      'ไม่มีการเชื่อมต่อ — Soty จะลองใหม่เมื่อติดต่อเพียร์ได้',
  'Search': 'ค้นหา',
  'Search messages': 'ค้นหาข้อความ',
  'Search in this chat': 'ค้นหาในแชทนี้',
  'No messages found': 'ไม่พบข้อความ',
  'Type to search your messages.': 'พิมพ์เพื่อค้นหาข้อความของคุณ',
  'All': 'ทั้งหมด',
  'Photos': 'รูปภาพ',
  'Voice': 'ข้อความเสียง',
  'Unread': 'ยังไม่ได้อ่าน',
  'The new version is signed with a different key. Save a backup, '
  'uninstall Soty, then install the new release by hand and restore '
  'the backup.':
      'เวอร์ชันใหม่ลงนามด้วยคีย์อื่น โปรดสำรองข้อมูล ถอนการติดตั้ง Soty '
      'แล้วติดตั้งเวอร์ชันใหม่ด้วยตนเองและกู้คืนจากข้อมูลสำรอง',
  'Backup': 'ข้อมูลสำรอง',
  'Export backup': 'ส่งออกข้อมูลสำรอง',
  'Encrypted file with your identity, contacts and messages.':
      'ไฟล์ที่เข้ารหัสซึ่งมีตัวตน รายชื่อติดต่อ และข้อความของคุณ',
  'Restore backup': 'กู้คืนข้อมูลสำรอง',
  'Replace the identity, contacts and messages on '
  'this device from a backup file.':
      'แทนที่ตัวตน รายชื่อติดต่อ และข้อความบนอุปกรณ์นี้ ด้วยข้อมูลจากไฟล์สำรอง',
  'Backup password': 'รหัสผ่านข้อมูลสำรอง',
  'Password must be at least {n} characters':
      'รหัสผ่านต้องมีอย่างน้อย {n} ตัวอักษร',
  'Backup created: {path}': 'สร้างข้อมูลสำรองแล้ว: {path}',
  'Backup restored': 'กู้คืนข้อมูลสำรองแล้ว',
  'Wrong password or damaged backup file': 'รหัสผ่านผิดหรือไฟล์สำรองเสียหาย',
  'Restore this backup?': 'กู้คืนข้อมูลสำรองนี้หรือไม่',
  'This replaces your identity, contacts and messages and restarts Soty.':
      'การทำเช่นนี้จะแทนที่ตัวตน รายชื่อติดต่อ และข้อความของคุณ แล้วรีสตาร์ต '
      'Soty',
  'Restore': 'กู้คืน',
  'Picking a file is not supported on this platform':
      'แพลตฟอร์มนี้ไม่รองรับการเลือกไฟล์',
  'Backup failed': 'สำรองข้อมูลไม่สำเร็จ',
  'Export': 'ส่งออก',
  'Copy code': 'คัดลอกรหัส',
  'Could not verify this contact': 'ไม่สามารถยืนยันรายชื่อติดต่อนี้ได้',
  'Safety number': 'รหัสความปลอดภัย',
  'Compare this code with {name} in person or over a trusted channel.':
      'เปรียบเทียบรหัสนี้กับ {name} ด้วยตนเองหรือผ่านช่องทางที่เชื่อถือได้',
  'Not verified': 'ยังไม่ได้ยืนยัน',
  'Verified': 'ยืนยันแล้ว',
  'Security code changed': 'รหัสความปลอดภัยเปลี่ยนไป',
  '{name} presented a new key. Compare the new code before trusting this '
  'chat.':
      '{name} แสดงคีย์ใหม่ โปรดเปรียบเทียบรหัสใหม่ก่อนเชื่อถือแชทนี้',
  'Mark as verified': 'ทำเครื่องหมายว่ายืนยันแล้ว',
  'Scan their code': 'สแกนรหัสของอีกฝ่าย',
  'Safety codes match': 'รหัสความปลอดภัยตรงกัน',
  'Safety codes do not match': 'รหัสความปลอดภัยไม่ตรงกัน',
  'Safety code unavailable': 'ไม่มีรหัสความปลอดภัย',
  'This contact has not published an Ed25519 key yet.':
      'รายชื่อติดต่อนี้ยังไม่ได้เผยแพร่คีย์ Ed25519',
  'Failed to save photo': 'บันทึกรูปไม่สำเร็จ',
  'Photo saved to {path}': 'บันทึกรูปไว้ที่ {path}',
  'Messaging with no server and no account. Pick a display name — it is '
  'signed into the invite other Soty users import to reach you.':
      'แชทได้โดยไม่ต้องมีเซิร์ฟเวอร์หรือบัญชี เลือกชื่อที่แสดง — '
      'ชื่อนี้จะถูกลงนามในคำเชิญที่ผู้ใช้ Soty คนอื่นนำเข้าเพื่อติดต่อคุณ',
  'Display name': 'ชื่อที่แสดง',
  'Roll another name': 'สุ่มชื่ออื่น',
  'Continue': 'ดำเนินการต่อ',
  'You can change your name later in the identity screen.':
      'เปลี่ยนชื่อได้ภายหลังในหน้าจอตัวตน',
  'Cancel': 'ยกเลิก',
  'Save': 'บันทึก',
  'Invite copied to clipboard': 'คัดลอกคำเชิญไปยังคลิปบอร์ดแล้ว',
  'Import invite': 'นำเข้าคำเชิญ',
  'Paste the invite JSON here': 'วางคำเชิญ JSON ที่นี่',
  'Import': 'นำเข้า',
  'Peer imported': 'นำเข้าเพียร์แล้ว',
  'Invite rejected': 'คำเชิญถูกปฏิเสธ',
  'Import contact': 'นำเข้ารายชื่อติดต่อ',
  'Paste invite JSON': 'วางคำเชิญ JSON',
  'Enter manually': 'กรอกด้วยตนเอง',
  'Unknown contact — import it first to reply.':
      'รายชื่อติดต่อที่ไม่รู้จัก — นำเข้าก่อนเพื่อตอบกลับ',
  'Add peer': 'เพิ่มเพียร์',
  'Peer X25519 public key (hex)': 'คีย์สาธารณะ X25519 ของเพียร์ (hex)',
  'Peer X25519 public key (hex) *': 'คีย์สาธารณะ X25519 ของเพียร์ (hex) *',
  'Name (optional)': 'ชื่อ (ไม่บังคับ)',
  'libp2p peer id (optional)': 'peer id ของ libp2p (ไม่บังคับ)',
  'Multiaddr (optional, e.g. /ip4/…/tcp/4001)':
      'Multiaddr (ไม่บังคับ เช่น /ip4/…/tcp/4001)',
  'Multiaddr (optional)': 'Multiaddr (ไม่บังคับ)',
  'Public key must be 64 hex characters': 'คีย์สาธารณะต้องมี 64 ตัวอักษร hex',
  'Add': 'เพิ่ม',
  'Identity': 'ตัวตน',
  'Unnamed': 'ไม่มีชื่อ',
  'Ed25519 (identity / signing)': 'Ed25519 (ตัวตน / การลงนาม)',
  'X25519 (address peers send to)': 'X25519 (ที่อยู่ที่เพียร์ส่งถึง)',
  'Copy invite': 'คัดลอกคำเชิญ',
  'Signed identity claim — paste it to import your key.':
      'คำยืนยันตัวตนที่ลงนามแล้ว — วางเพื่อนำเข้าคีย์ของคุณ',
  'Paste a friend’s signed invite to add them.':
      'วางคำเชิญที่ลงนามแล้วของเพื่อนเพื่อเพิ่มเพื่อน',
  'Add a peer': 'เพิ่มเพียร์',
  'Paste their X25519 key (+ optional libp2p address) to start a '
  'conversation.':
      'วางคีย์ X25519 ของอีกฝ่าย (+ ที่อยู่ libp2p ถ้าต้องการ) '
      'เพื่อเริ่มบทสนทนา',
  'Pruning': 'การล้างข้อมูล',
  'Retention & integrity roots.': 'การเก็บรักษาและรากความสมบูรณ์',
  'Public key copied': 'คัดลอกคีย์สาธารณะแล้ว',
  'Pruning integrity roots': 'รากความสมบูรณ์ของการล้างข้อมูล',
  'No batches pruned yet.': 'ยังไม่มีชุดข้อมูลที่ถูกล้าง',
  'Cutoff {ts}': 'ขอบเขตเวลา {ts}',
  'count: {n}\n{root}': 'จำนวน: {n}\n{root}',
  'New chat': 'แชทใหม่',
  'Start': 'เริ่ม',
  'Invalid public key': 'คีย์สาธารณะไม่ถูกต้อง',
  'Chats': 'แชท',
  'No conversations yet.\nAdd a peer to start.':
      'ยังไม่มีบทสนทนา\nเพิ่มเพียร์เพื่อเริ่มต้น',
  'online': 'ออนไลน์',
  'offline': 'ออฟไลน์',
  'last seen just now': 'เพิ่งเห็นเมื่อสักครู่',
  'last seen {n} min ago': 'เห็นล่าสุด {n} นาทีที่แล้ว',
  'last seen {n} h ago': 'เห็นล่าสุด {n} ชม. ที่แล้ว',
  'last seen {n} d ago': 'เห็นล่าสุด {n} วันที่แล้ว',
  'No messages yet.': 'ยังไม่มีข้อความ',
  'Text message': 'ข้อความ',
  'Message exceeds the 4 KB limit': 'ข้อความเกินขีดจำกัด 4 KB',
  'Message could not be sent': 'ส่งข้อความไม่สำเร็จ',
  'Reply': 'ตอบกลับ',
  'Forward': 'ส่งต่อ',
  'Copy': 'คัดลอก',
  'Share': 'แชร์',
  'Copied': 'คัดลอกแล้ว',
  'Forward to': 'ส่งต่อไปยัง',
  'Group': 'กลุ่ม',
  'No conversations yet.': 'ยังไม่มีบทสนทนา',
  'Recent': 'ล่าสุด',
  'Emoji': 'อีโมจิ',
  'No recent emoji': 'ไม่มี Emoji ที่ใช้ล่าสุด',
  'Smileys & emotion': 'หน้ายิ้มและอารมณ์',
  'People & gestures': 'ผู้คนและท่าทาง',
  'Animals & nature': 'สัตว์และธรรมชาติ',
  'Food & drink': 'อาหารและเครื่องดื่ม',
  'Travel & places': 'การเดินทางและสถานที่',
  'Activities': 'กิจกรรม',
  'Objects': 'สิ่งของ',
  'Symbols': 'สัญลักษณ์',
  'Peers': 'เพียร์',
  'Rename chat': 'เปลี่ยนชื่อแชท',
  'Rename contact': 'เปลี่ยนชื่อรายชื่อติดต่อ',
  'No contacts yet.\nImport an invite to start.':
      'ยังไม่มีรายชื่อติดต่อ\nนำเข้าคำเชิญเพื่อเริ่มต้น',
  'Chat name': 'ชื่อแชท',
  'Name updated': 'อัปเดตชื่อแล้ว',
  'Unlock Soty': 'ปลดล็อก Soty',
  'Soty is locked': 'Soty ถูกล็อก',
  'Enter your password to continue.': 'กรอกรหัสผ่านเพื่อดำเนินการต่อ',
  'Password': 'รหัสผ่าน',
  'Incorrect password': 'รหัสผ่านไม่ถูกต้อง',
  'Unlock with fingerprint': 'ปลดล็อกด้วยลายนิ้วมือ',
  'Unlock': 'ปลดล็อก',
  'Invite link copied to clipboard': 'คัดลอกลิงก์คำเชิญไปยังคลิปบอร์ดแล้ว',
  'My QR code': 'QR ของฉัน',
  'Copy invite link': 'คัดลอกลิงก์คำเชิญ',
  'No identity yet.': 'ยังไม่มีตัวตน',
  'Others add you by scanning this code from Settings → Scan QR code.':
      'ผู้อื่นเพิ่มคุณได้โดยสแกนรหัสนี้จาก การตั้งค่า → สแกน QR',
  'Copy invite text': 'คัดลอกข้อความคำเชิญ',
  'Retry': 'ลองใหม่',
  'Scan QR code': 'สแกน QR',
  'Point the camera at a Soty contact QR code.':
      'ส่องกล้องไปที่ QR ของรายชื่อติดต่อ Soty',
  'Camera unavailable. Allow camera permission and retry.':
      'กล้องไม่พร้อมใช้งาน อนุญาตสิทธิ์กล้องแล้วลองใหม่',
  'Contact added from QR code': 'เพิ่มรายชื่อติดต่อจาก QR แล้ว',
  'Invalid host link': 'ลิงก์โฮสต์ไม่ถูกต้อง',
  'Relay host added': 'เพิ่มโฮสต์รีเลย์แล้ว',
  'Relay host list is full (max {max})':
      'รายการโฮสต์รีเลย์เต็มแล้ว (สูงสุด {max})',
  'Add relay host': 'เพิ่มโฮสต์รีเลย์',
  'Disable app lock': 'ปิดการล็อกแอป',
  'Enter your current password.': 'กรอกรหัสผ่านปัจจุบัน',
  'Current password': 'รหัสผ่านปัจจุบัน',
  'Confirm your current password.': 'ยืนยันรหัสผ่านปัจจุบัน',
  'Biometrics are not available on this device':
      'อุปกรณ์นี้ไม่รองรับไบโอเมตริก',
  'Enable fingerprint unlock': 'เปิดใช้การปลดล็อกด้วยลายนิ้วมือ',
  'Enter your password to confirm.': 'กรอกรหัสผ่านเพื่อยืนยัน',
  'Set app lock password': 'ตั้งรหัสผ่านล็อกแอป',
  'Enable lock': 'เปิดใช้การล็อก',
  'Confirm': 'ยืนยัน',
  'Settings': 'การตั้งค่า',
  'Contact': 'รายชื่อติดต่อ',
  'Show this code so others can add you.': 'แสดงรหัสนี้ให้ผู้อื่นเพิ่มคุณ',
  'Add a contact by scanning their code.':
      'เพิ่มรายชื่อติดต่อโดยสแกนรหัสของอีกฝ่าย',
  'Paste the invite instead of a QR.': 'วางคำเชิญแทน QR',
  'A soty:// link that opens Soty to add you.':
      'ลิงก์ soty:// ที่เปิด Soty เพื่อเพิ่มคุณ',
  'Security': 'ความปลอดภัย',
  'App lock': 'การล็อกแอป',
  'Require a password to open Soty.': 'ต้องใช้รหัสผ่านเพื่อเปิด Soty',
  'Change password': 'เปลี่ยนรหัสผ่าน',
  'Fingerprint unlock': 'ปลดล็อกด้วยลายนิ้วมือ',
  'Unlock with biometrics instead of typing the password.':
      'ปลดล็อกด้วยไบโอเมตริกแทนการพิมพ์รหัสผ่าน',
  'Network': 'เครือข่าย',
  'Peers in network': 'เพียร์ในเครือข่าย',
  '{n} registered · {online} online': 'ลงทะเบียน {n} · ออนไลน์ {online}',
  'Active connections': 'การเชื่อมต่อที่ใช้งานอยู่',
  appLockResetNotice:
      'รีเซ็ตการล็อกแอปแล้ว: รหัสผ่านที่บันทึกไว้เสียหาย '
      'โปรดตั้งรหัสผ่านใหม่ในการตั้งค่า',
  '{n} visible · {connected} connected': 'เห็น {n} · เชื่อมต่อ {connected}',
  '{n} of {max} direct peers in exchange':
      '{n} จาก {max} เพียร์โดยตรงในการแลกเปลี่ยน',
  'About': 'เกี่ยวกับ',
  'Version': 'เวอร์ชัน',
  'Source and releases': 'ซอร์สโค้ดและรุ่นเผยแพร่',
  'Source code': 'ซอร์สโค้ด',
  'Release page {v}': 'หน้าการเผยแพร่ {v}',
  'Link copied to clipboard': 'คัดลอกลิงก์ไปยังคลิปบอร์ดแล้ว',
  'Active peers limit': 'ขีดจำกัดเพียร์ที่ใช้งาน',
  'Keep at most {n} direct peers connected.':
      'เชื่อมต่อเพียร์โดยตรงไม่เกิน {n} ราย',
  'Relay hosts': 'โฮสต์รีเลย์',
  'Connected': 'เชื่อมต่อแล้ว',
  'Offline': 'ออฟไลน์',
  'Remove host': 'ลบโฮสต์',
  'Paste a ws:// URL or a soty:// host link.':
      'วาง URL แบบ ws:// หรือลิงก์โฮสต์ soty://',
  'Tracker discovery': 'การค้นหาผ่านแทร็กเกอร์',
  'Peers found via trackers: {n}.': 'พบเพียร์ผ่านแทร็กเกอร์: {n}',
  'How many direct peers the device keeps available at once. Raise it for '
  'dense meshes; lower it to save battery and traffic.':
      'จำนวนเพียร์โดยตรงที่อุปกรณ์เก็บไว้พร้อมใช้ในแต่ละครั้ง '
      'เพิ่มสำหรับเมชที่หนาแน่น ลดเพื่อประหยัดแบตเตอรี่และทราฟฟิก',
  'Apply': 'นำไปใช้',
  'Use {min}–{max} characters': 'ใช้ {min}–{max} ตัวอักษร',
  'Passwords do not match': 'รหัสผ่านไม่ตรงกัน',
  'Repeat password': 'ยืนยันรหัสผ่านอีกครั้ง',
  'A relay host stores only encrypted envelopes. Anyone running one can see '
  'who talks to whom, so use hosts you trust.':
      'โฮสต์รีเลย์เก็บเฉพาะซองที่เข้ารหัส ผู้ที่ให้บริการโฮสต์จะเห็นว่าใครคุยก'
      'ับใคร โปรดใช้โฮสต์ที่คุณไว้ใจ',
  'Host': 'โฮสต์',
  'ws://host:port/ws or soty://host?addr=…':
      'ws://host:port/ws หรือ soty://host?addr=…',
  'Appearance': 'รูปลักษณ์',
  'Language': 'ภาษา',
  'Theme': 'ธีม',
  'System': 'ระบบ',
  'Light': 'สว่าง',
  'Dark': 'มืด',
  'Failed to start Soty:\n{error}': 'เริ่ม Soty ไม่สำเร็จ:\n{error}',
  'Invalid relay host link': 'ลิงก์โฮสต์รีเลย์ไม่ถูกต้อง',
  'Relay host list is full': 'รายการโฮสต์รีเลย์เต็มแล้ว',
  'Invalid invite link': 'ลิงก์คำเชิญไม่ถูกต้อง',
  'Insecure or expired invite': 'คำเชิญไม่ปลอดภัยหรือหมดอายุ',
  'Messages': 'ข้อความ',
  'Encrypted message': 'ข้อความที่เข้ารหัส',
  'Send with Enter': 'ส่งด้วย Enter',
  'Press Enter to send; turn it off to add a new line.':
      'กด Enter เพื่อส่ง ปิดเพื่อขึ้นบรรทัดใหม่',
  'Storage': 'ที่เก็บข้อมูล',
  'Keep messages': 'เก็บข้อความ',
  'Save sent messages': 'บันทึกข้อความที่ส่งแล้ว',
  'Relay failover': 'การสลับรีเลย์',
  'Only configured relays': 'เฉพาะรีเลย์ที่ตั้งค่าไว้',
  'Automatic fallback': 'สลับอัตโนมัติ',
  'Relays you used before stay available; new tracker relays are ignored.':
      'รีเลย์ที่คุณเคยใช้จะยังคงใช้งานได้ รีเลย์ใหม่จากตัวติดตามจะถูกเพิกเฉย',
  'Private relay': 'รีเลย์ส่วนตัว',
  'Only public wss:// relays can be shared.':
      'แชร์ได้เฉพาะรีเลย์ wss:// '
      'สาธารณะเท่านั้น',
  'Relay sharing': 'การแชร์รีเลย์',
  'Share your public relays with people you talk to.':
      'แชร์รีเลย์สาธารณะของค'
      'ุณกับคนที่คุณคุยด้วย',
  'Last verified {date}': 'ตรวจสอบล่าสุด {date}',
  'Use relays learned from hosts when the configured ones '
  'are unreachable.':
      'ใช้รีเลย์ที่เรียนรู้จากโฮสต์เมื่อติดต่อรีเลย์ที่ตั้งค่าไว้ไม่ได้',
  'Keep my sent messages on this device so they stay readable after '
  'restart':
      'เก็บข้อความที่ฉันส่งไว้บนอุปกรณ์นี้เพื่อให้ยังอ่านได้หลังรีสตาร์ต',
  'How long your own conversations stay on this device. Envelopes you only '
  'relay for others are always pruned after 30 days (capped at 10 GB).':
      'ระยะเวลาที่บทสนทนาของคุณถูกเก็บบนอุปกรณ์นี้ ซองที่คุณเพียงรีเลย์ให้ผู้อ'
      'ื่นจะถูกล้างหลัง 30 วันเสมอ (ไม่เกิน 10 GB)',
  '{n} days': '{n} วัน',
  'Forever': 'ตลอดไป',
  'New group': 'กลุ่มใหม่',
  'Group name': 'ชื่อกลุ่ม',
  'Members: {n}': 'สมาชิก: {n}',
  'Create': 'สร้าง',
  'Add peers first.': 'เพิ่มเพียร์ก่อน',
  'Notifications': 'การแจ้งเตือน',
  'Message notifications': 'การแจ้งเตือนข้อความ',
  'Enabled on this device': 'เปิดใช้บนอุปกรณ์นี้',
  'Blocked by the system': 'ถูกบล็อกโดยระบบ',
  'Not available: {reason}': 'ไม่พร้อมใช้งาน: {reason}',
  'Not supported on this platform': 'แพลตฟอร์มนี้ไม่รองรับ',
  'Checking notification support…': 'กำลังตรวจสอบการรองรับการแจ้งเตือน…',
  'Open system notification settings': 'เปิดการตั้งค่าการแจ้งเตือนของระบบ',
  'Send test notification': 'ส่งการแจ้งเตือนทดสอบ',
  'Test notification sent': 'ส่งการแจ้งเตือนทดสอบแล้ว',
  'Notifications are blocked by the system': 'การแจ้งเตือนถูกบล็อกโดยระบบ',
  'Test notification failed: {reason}':
      'ส่งการแจ้งเตือนทดสอบไม่สำเร็จ: {reason}',
  'Test notification': 'การแจ้งเตือนทดสอบ',
  'Open': 'เปิด',
  'Mesh (BLE/Wi-Fi Direct)': 'เมช (BLE/Wi-Fi Direct)',
  '{n} nodes in range': '{n} โหนดในระยะ',
  'Off': 'ปิด',
  'Permission required': 'ต้องอนุญาตสิทธิ์',
  'Unavailable': 'ไม่พร้อมใช้งาน',
  'Background': 'การทำงานเบื้องหลัง',
  'Background delivery': 'การส่งในเบื้องหลัง',
  'On. Messages arrive while the phone is on.':
      'เปิดอยู่ ข้อความจะมาถึงขณะโทรศัพท์เปิดอยู่',
  'Android may delay messages. Allow Soty to run without battery '
  'restrictions.':
      'Android อาจหน่วงข้อความ ให้ Soty ทำงานโดยไม่มีข้อจำกัดแบตเตอรี่',
  'Allow': 'อนุญาต',
  'Battery optimization': 'การประหยัดแบตเตอรี่',
  'No restrictions': 'ไม่มีข้อจำกัด',
  'Restricted by the system': 'ถูกจำกัดโดยระบบ',
  'Checking…': 'กำลังตรวจสอบ…',
  'Read receipts': 'การแจ้งอ่าน',
  'Send read receipts so others know when you have read their messages.':
      'ส่งการแจ้งอ่านให้อีกฝ่ายรู้ว่าคุณอ่านข้อความแล้ว',
  'Sending': 'กำลังส่ง',
  'Sent': 'ส่งแล้ว',
  'Delivered': 'ส่งถึงแล้ว',
  'Read': 'อ่านแล้ว',
  'Update available': 'มีการอัปเดต',
  'Version {v} is available': 'มีเวอร์ชัน {v} ให้ใช้งาน',
  'Download': 'ดาวน์โหลด',
  'Install': 'ติดตั้ง',
  'Hide': 'ซ่อน',
  'Remind later': 'เตือนภายหลัง',
  'Allow Soty to install apps, then tap Install again.':
      'อนุญาตให้ Soty ติดตั้งแอป แล้วแตะติดตั้งอีกครั้ง',
  'Download failed': 'ดาวน์โหลดไม่สำเร็จ',
  'The downloaded file failed its checksum check':
      'ไฟล์ที่ดาวน์โหลดไม่ผ่านการตรวจสอบค่าแฮช',
  'Check for updates': 'ตรวจหาการอัปเดต',
  'Could not check for updates': 'ตรวจหาการอัปเดตไม่สำเร็จ',
  'You have the latest version': 'คุณใช้เวอร์ชันล่าสุดแล้ว',
  'Current version: {v}': 'เวอร์ชันปัจจุบัน: {v}',
  'Release notes': 'มีอะไรใหม่',
  'Close': 'ปิด',
  'Voice message': 'ข้อความเสียง',
  'Photo': 'รูปภาพ',
  'Recording… {s} s left': 'กำลังบันทึก… เหลือ {s} วินาที',
  'Photo is too large (max {kb} KB)': 'รูปใหญ่เกินไป (สูงสุด {kb} KB)',
  'Voice message is too short': 'ข้อความเสียงสั้นเกินไป',
  'Voice message is too large': 'ข้อความเสียงใหญ่เกินไป',
  'Microphone permission is required': 'ต้องอนุญาตสิทธิ์ไมโครโฟน',
  'Recording failed': 'บันทึกไม่สำเร็จ',
  'Voice message failed': 'เล่นข้อความเสียงไม่สำเร็จ',
  'Photo unavailable': 'รูปไม่พร้อมใช้งาน',
  'Unsupported photo format': 'รูปแบบรูปไม่รองรับ',
  'Play voice message': 'เล่นข้อความเสียง',
  'Stop': 'หยุด',
  'Not delivered yet ({n})':
      'ยังไม่ส่งถึง ({n})',
  'Message not delivered yet — Soty will retry when the peer is '
  'reachable.':
      'ยังไม่ได้ส่งถึง — Soty จะลองใหม่เมื่อติดต่อผู้รับได้',
  'Report abuse': 'รายงานการใช้งานในทางที่ผิด',
  'Opens the report form on soty.su in a browser':
      'เปิดแบบฟอร์มรายงานบน soty.su ในเบราว์เซอร์',
  'Link copied': 'คัดลอกลิงก์แล้ว',
  'Block contact': 'บล็อกผู้ติดต่อ',
  'Messages from this contact are ignored and never decrypted.':
      'ข้อความจากผู้ติดต่อนี้จะถูกเพิกเฉยและไม่ถูกถอดรหัส',
  'You blocked this contact. Unblock it in the safety screen.':
      'คุณบล็อกผู้ติดต่อนี้แล้ว ยกเลิกการบล็อกได้ที่หน้าจอรหัสความปลอดภัย',
  'Privacy policy': 'นโยบายความเป็นส่วนตัว',
  'Terms of use': 'ข้อกำหนดการใช้งาน',
  'Keys cannot be read': 'อ่านกุญแจไม่ได้',
  'This usually happens when app data was restored from a '
      'system backup: the backup holds the encrypted keys, but '
      'the device key that decrypts them stayed on the old '
      'phone. Messages cannot be decrypted without it.':
      'มักเกิดขึ้นเมื่อข้อมูลแอปถูกกู้คืนจากข้อมูลสำรองของระบบ: '
      'สำรองมีกุญแจที่เข้ารหัสไว้ '
      'แต่กุญแจของอุปกรณ์ที่ใช้ถอดรหัสยังอยู่บนโทรศัพท์เครื่องเ'
      'ก่า หากไม่มีกุญแจนั้นจะถอดรหัสข้อความไม่ได้',
  'Start over': 'เริ่มใหม่',
  'Try again': 'ลองอีกครั้ง',
  'Delete local data': 'ลบข้อมูลในเครื่อง',
  'Start over deletes the local database and media on this '
      'device. If you have a Soty backup file, restore it in '
      'Settings after the app starts.':
      '"เริ่มใหม่" จะลบฐานข้อมูลและไฟล์สื่อในเครื่องนี้ '
      'หากคุณมีไฟล์สำรอง Soty '
      'ให้กู้คืนในการตั้งค่าหลังแอปเริ่มทำงาน',
  'Peer-to-peer': 'เพียร์ทูเพียร์',
  'Mesh': 'เมช',
  'Relay': 'รีเลย์',
  'Radio': 'วิทยุ',
  'Sent via {channels}': 'ส่งผ่าน {channels}',
  'Waiting for confirmation': 'กำลังรอการยืนยัน',
  'Leave in queue': 'เก็บไว้ในคิว',
  'No channel can carry this message ({n})':
      'ไม่มีช่องทางใดส่งข้อความนี้ได้ ({n})',
  'Soty keeps it and sends it when a channel that can carry it appears.':
      'Soty จะเก็บไว้และส่งเมื่อมีช่องทางที่ส่งได้',
  'Waiting for the peer ({n})':
      'กำลังรอคู่สนทนา ({n})',
  'Soty will send it as soon as the peer is reachable.':
      'Soty จะส่งทันทีที่ติดต่อคู่สนทนาได้',
  'Use radio (LoRa)': 'ใช้วิทยุ (LoRa)',
  'Always': 'เสมอ',
  'Not connected': 'ไม่ได้เชื่อมต่อ',
  'Connecting…': 'กำลังเชื่อมต่อ…',
  'Waiting for network': 'กำลังรอเครือข่าย',
  'It works nearby without the internet. '
  'Soty is not a VPN or a bypass tool.':
      'เมื่ออยู่ใกล้กัน ใช้งานได้โดยไม่ต้องมีอินเทอร์เน็ต Soty ไม่ใช่ '
      'VPN และไม่ใช่เครื่องมือหลบเลี่ยงการบล็อก',
  'Message info': 'ข้อมูลข้อความ',
  'Incoming': 'ขาเข้า',
  'Outgoing': 'ขาออก',
  'Created': 'สร้างเมื่อ',
  'Message ID': 'รหัสข้อความ',
  'From': 'จาก',
  'To': 'ถึง',
  'Channels': 'ช่องทาง',
  'Received via': 'รับผ่าน',
  'Hops': 'ฮอป',
  'Attachment': 'ไฟล์แนบ',
  'Reply to': 'ตอบกลับ',
  'Correlation': 'ความเชื่อมโยง',
  'Signature chain': 'ห่วงโซ่ลายเซ็น',
  'Signature chain mismatch': 'ห่วงโซ่ลายเซ็นไม่ตรงกัน',
  'Delivery timeline': 'ประวัติการส่ง',
  'Status updated': 'อัปเดตสถานะแล้ว',
  'Queued': 'อยู่ในคิว',
  'Restore default relay': 'คืนค่ารีเลย์เริ่มต้น',
  'Manage relays': 'จัดการรีเลย์',
  'Relays': 'รีเลย์',
  'Active relays': 'รีเลย์ที่ใช้งาน',
  'Removed relays': 'รีเลย์ที่นำออก',
  'Declined invitations': 'คำเชิญที่ปฏิเสธ',
  'Connect': 'เชื่อมต่อ',
  'Forget': 'ลืม',
  'Nothing here': 'ไม่มีรายการ',
  'No pinned identity': 'ไม่มีการตรึงตัวตน',
  'Relay found on your network': 'พบรีเลย์ในเครือข่ายของคุณ',
  'Not now': 'ไม่ใช่ตอนนี้',
  'Search in local network': 'ค้นหาในเครือข่ายท้องถิ่น',
  'Found on your network': 'พบในเครือข่ายของคุณ',
  'No relays found': 'ไม่พบรีเลย์',
  'Connection': 'การเชื่อมต่อ',
  'Scan': 'สแกน',
  'Scanning…': 'กำลังสแกน…',
  'No radio found': 'ไม่พบวิทยุ',
  'Enter a valid host:port': 'กรอก host:port ที่ถูกต้อง',
  'Disconnect': 'ตัดการเชื่อมต่อ',
  'Pin': 'ปักหมุด',
  'Unpin': 'เลิกปักหมุด',
  'Pinned messages': 'ข้อความที่ปักหมุด',
  'Pinned message': 'ข้อความที่ปักหมุด',
  'Blocked users': 'ผู้ใช้ที่ถูกบล็อก',
  'No blocked users': 'ไม่มีผู้ใช้ที่ถูกบล็อก',
  'Unblock': 'เลิกบล็อก',
  '{n} blocked': 'บล็อกแล้ว {n} รายการ',
};
