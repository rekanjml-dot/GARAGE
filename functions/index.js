const { onDocumentCreated } = require("firebase-functions/v2/firestore");
const { initializeApp } = require("firebase-admin/app");
const { getFirestore, FieldValue } = require("firebase-admin/firestore");
const { getMessaging } = require("firebase-admin/messaging");

initializeApp();

exports.sendUserNotification = onDocumentCreated(
  {
    document: "users/{userId}/notifications/{notificationId}",
    region: "asia-south1",
  },
  async (event) => {
    const notification = event.data?.data();
    if (!notification) return;

    const userId = event.params.userId;
    const userRef = getFirestore().collection("users").doc(userId);
    const userSnap = await userRef.get();
    if (!userSnap.exists) return;

    const tokens = Array.isArray(userSnap.data().fcmTokens)
      ? [...new Set(userSnap.data().fcmTokens.filter((token) => typeof token === "string" && token.length > 0))]
      : [];

    if (tokens.length === 0) return;

    const message = {
      tokens,
      notification: {
        title: String(notification.title || "GARAGE"),
        body: String(notification.message || "ئاگادارکردنەوەی نوێت هەیە"),
      },
      data: {
        type: String(notification.type || ""),
        cargoId: String(notification.cargoId || ""),
        notificationId: event.params.notificationId,
      },
      android: {
        priority: "high",
        notification: {
          channelId: "garage_notifications",
          sound: "default",
        },
      },
    };

    const response = await getMessaging().sendEachForMulticast(message);
    const invalidTokens = [];
    response.responses.forEach((result, index) => {
      if (!result.success && result.error &&
          ["messaging/registration-token-not-registered", "messaging/invalid-registration-token"].includes(result.error.code)) {
        invalidTokens.push(tokens[index]);
      }
    });

    if (invalidTokens.length > 0) {
      await userRef.update({ fcmTokens: FieldValue.arrayRemove(...invalidTokens) });
    }
  }
);
