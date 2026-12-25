ALTER TABLE "push_devices"
  DROP CONSTRAINT "push_devices_provider_check",
  ADD CONSTRAINT "push_devices_provider_check" CHECK ("provider" IN ('huawei', 'harmony'));
