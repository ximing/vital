CREATE TABLE "agent_material_fingerprints" (
	"user_id" char(36) NOT NULL,
	"kind" varchar(32) NOT NULL,
	"subject" varchar(36) DEFAULT '' NOT NULL,
	"fingerprint" text NOT NULL,
	"updated_at" timestamp with time zone NOT NULL,
	CONSTRAINT "agent_material_fingerprints_pkey" PRIMARY KEY ("user_id", "kind", "subject")
);
