import { DEFAULT_NOTIFICATION_PREFS, type NotificationPrefs } from '@vital/dto';
import { Service } from '@rabjs/react';
import { client } from '@/api/client';
import { AuthService } from '@/services/auth.service';

export class NotificationsSectionService extends Service {
  get auth(): AuthService {
    return this.resolve(AuthService);
  }

  get prefs(): NotificationPrefs {
    return this.auth.user?.notifications ?? DEFAULT_NOTIFICATION_PREFS;
  }

  async savePrefs(next: NotificationPrefs): Promise<void> {
    this.auth.setUser(await client.updateMe({ notifications: next }));
  }
}
