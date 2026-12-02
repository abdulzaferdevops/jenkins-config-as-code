#!/usr/bin/env python3
"""jenkins_backups.py - Lab 9: OCI Object Storage side of the Jenkins backups (runs on the laptop).

  setup      create (or check) the private bucket, a 7-day retention rule, a 14-day
             lifecycle rule and a write-only upload link (PAR) for the Jenkins server.
             The link is saved to jenkins-backup.par and never printed.
  list       list the backups in the bucket, newest last.
  read-par   create a 1-hour read link for one backup (default: the newest), saved to
             restore.par, for the restore drill.

Uses your OCI CLI/SDK config (~/.oci/config). Nothing here needs a key on the server.

  python scripts/jenkins_backups.py setup --compartment <ocid>
  python scripts/jenkins_backups.py list
  python scripts/jenkins_backups.py read-par [object-name]
"""
import argparse
import datetime as dt
import os
import sys

import oci
from oci.object_storage import models as m

BUCKET = "ci-labs-jenkins-backups"
PREFIX = "jenkins/"
RETENTION_DAYS = 7      # backups cannot be deleted or overwritten for this long
DELETE_AFTER_DAYS = 14  # lifecycle rule removes them after this
WRITE_PAR_DAYS = 90


def client(profile):
    config = oci.config.from_file(profile_name=profile)
    return oci.object_storage.ObjectStorageClient(config), config


def full_url(os_client, par):
    if getattr(par, "full_path", None):
        return par.full_path
    return os_client.base_client.endpoint.rstrip("/") + par.access_uri


def save_secret(path, text):
    with open(path, "w", encoding="ascii", newline="\n") as fh:
        fh.write(text + "\n")
    try:
        os.chmod(path, 0o600)
    except OSError:
        pass


def bucket_exists(os_client, ns):
    try:
        os_client.get_bucket(ns, BUCKET)
        return True
    except oci.exceptions.ServiceError as err:
        if err.status == 404:
            return False
        raise


def cmd_setup(args):
    os_client, config = client(args.profile)
    ns = os_client.get_namespace().data
    region = config.get("region")
    print(f"region {region}, bucket {BUCKET}")

    if bucket_exists(os_client, ns):
        print("bucket: exists")
    else:
        if not args.compartment:
            sys.exit("the bucket does not exist yet: pass --compartment <compartment OCID>")
        os_client.create_bucket(ns, m.CreateBucketDetails(
            name=BUCKET, compartment_id=args.compartment,
            public_access_type="NoPublicAccess", storage_tier="Standard",
            versioning="Disabled", object_events_enabled=False,
            freeform_tags={"lab": "jenkins-config-as-code"}))
        print("bucket: created (private, no public access)")

    rules = os_client.list_retention_rules(ns, BUCKET).data.items or []
    if rules:
        print(f"retention: {len(rules)} rule(s) already set")
    else:
        os_client.create_retention_rule(ns, BUCKET, m.CreateRetentionRuleDetails(
            display_name=f"keep-{RETENTION_DAYS}-days",
            duration=m.Duration(time_amount=RETENTION_DAYS, time_unit="DAYS")))
        print(f"retention: objects cannot be deleted or overwritten for {RETENTION_DAYS} days")

    try:
        os_client.put_object_lifecycle_policy(ns, BUCKET, m.PutObjectLifecyclePolicyDetails(items=[
            m.ObjectLifecycleRule(
                name=f"delete-after-{DELETE_AFTER_DAYS}-days", target="objects", action="DELETE",
                time_amount=DELETE_AFTER_DAYS, time_unit="DAYS", is_enabled=True,
                object_name_filter=m.ObjectNameFilter(inclusion_prefixes=[PREFIX]))]))
        print(f"lifecycle: backups are deleted after {DELETE_AFTER_DAYS} days")
    except oci.exceptions.ServiceError as err:
        print(f"lifecycle: NOT SET ({err.status} {err.code})")
        print("  Object Storage needs permission to delete on your behalf. A tenancy admin adds:")
        print(f"    Allow service objectstorage-{region} to manage object-family in compartment <compartment name>")
        print("  Then run setup again. Until then, old backups are kept (they are small).")

    existing = [p for p in os_client.list_preauthenticated_requests(ns, BUCKET).data
                if p.access_type == "AnyObjectWrite"]
    if existing and not args.new_par:
        print(f"upload link: {len(existing)} write link(s) already exist, newest expires "
              f"{max(p.time_expires for p in existing):%Y-%m-%d}. Use --new-par to make another.")
        return
    expires = dt.datetime.now(dt.timezone.utc) + dt.timedelta(days=WRITE_PAR_DAYS)
    par = os_client.create_preauthenticated_request(ns, BUCKET, m.CreatePreauthenticatedRequestDetails(
        name=f"jenkins-backup-write-{dt.date.today():%Y%m%d}", access_type="AnyObjectWrite",
        bucket_listing_action="Deny", time_expires=expires)).data
    save_secret(args.out, full_url(os_client, par))
    print(f"upload link: write-only, no listing, expires {expires:%Y-%m-%d}; saved to {args.out} (not printed)")


def backups(os_client, ns):
    objs = oci.pagination.list_call_get_all_results(
        os_client.list_objects, ns, BUCKET, prefix=PREFIX, fields="name,size,timeCreated").data.objects
    return sorted([o for o in objs if o.name.endswith(".enc")], key=lambda o: o.time_created)


def cmd_list(args):
    os_client, _ = client(args.profile)
    ns = os_client.get_namespace().data
    items = backups(os_client, ns)
    for o in items:
        print(f"{o.time_created:%Y-%m-%d %H:%M} UTC  {o.size / 1048576:7.1f} MB  {o.name}")
    print(f"{len(items)} backup(s)")


def cmd_read_par(args):
    os_client, _ = client(args.profile)
    ns = os_client.get_namespace().data
    name = args.object
    if not name:
        items = backups(os_client, ns)
        if not items:
            sys.exit("no backups in the bucket yet")
        name = items[-1].name
    expires = dt.datetime.now(dt.timezone.utc) + dt.timedelta(hours=1)
    par = os_client.create_preauthenticated_request(ns, BUCKET, m.CreatePreauthenticatedRequestDetails(
        name=f"jenkins-restore-read-{dt.datetime.now():%Y%m%d%H%M}", access_type="ObjectRead",
        object_name=name, time_expires=expires)).data
    save_secret(args.out, full_url(os_client, par))
    print(f"read link for {name}: expires {expires:%H:%M} UTC; saved to {args.out} (not printed)")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--profile", default=os.environ.get("OCI_CLI_PROFILE", "RIHAL"))
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("setup")
    s.add_argument("--compartment", help="compartment OCID (only needed to create the bucket)")
    s.add_argument("--new-par", action="store_true", help="create a new upload link even if one exists")
    s.add_argument("--out", default="jenkins-backup.par")
    sub.add_parser("list")
    r = sub.add_parser("read-par")
    r.add_argument("object", nargs="?")
    r.add_argument("--out", default="restore.par")
    args = ap.parse_args()
    {"setup": cmd_setup, "list": cmd_list, "read-par": cmd_read_par}[args.cmd](args)


if __name__ == "__main__":
    main()
