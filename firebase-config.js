// ใส่ค่า firebaseConfig จาก Firebase console > Project settings > Your apps > Web app
// ค่าเหล่านี้ออกแบบให้อยู่ในหน้าเว็บได้ ไม่ใช่รหัสลับ ความปลอดภัยของข้อมูลมาจาก firestore.rules
// ถ้าปล่อยเป็น null แอปจะทำงานแบบ "บันทึกในเครื่องนี้เท่านั้น"
window.FIREBASE_CONFIG = null;

/* ตัวอย่าง:
window.FIREBASE_CONFIG = {
  apiKey: "AIza...",
  authDomain: "your-project.firebaseapp.com",
  projectId: "your-project",
  storageBucket: "your-project.firebasestorage.app",
  messagingSenderId: "1234567890",
  appId: "1:1234567890:web:abcdef"
};
*/
