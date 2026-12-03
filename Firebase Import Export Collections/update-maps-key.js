const admin = require('firebase-admin');
const serviceAccount = require('./serviceAccountKey.json');

admin.initializeApp({
  credential: admin.credential.cert(serviceAccount)
});

const db = admin.firestore();
db.settings({ 
  ignoreUndefinedProperties: true,
  databaseId: 'default'
});

async function updateGoogleMapsKey() {
  try {
    const apiKey = (process.env.GORIDE_MAPS_SETTINGS_KEY || '').trim();
    if (!apiKey) {
      console.error('Set GORIDE_MAPS_SETTINGS_KEY to the key the apps should read from settings.');
      process.exit(1);
    }
    
    // Update settings/global document with Google Maps API Key
    await db.collection('settings').doc('global').set({
      googleMapKey: apiKey
    }, { merge: true });
    
    console.log('✅ Google Maps API Key added to settings/global');
    
    // Also update settings/globalKey if it exists
    await db.collection('settings').doc('globalKey').set({
      googleMapKey: apiKey
    }, { merge: true });
    
    console.log('✅ Google Maps API Key added to settings/globalKey');
    
  } catch (error) {
    console.error('❌ Error:', error.message);
  }
  
  process.exit(0);
}

updateGoogleMapsKey();
