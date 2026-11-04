// Lab 9: the CI/CD lab jobs, defined with Job DSL and applied by Configuration as Code.
// Each job's behaviour (stages, parameters, options) lives in its own repository's
// Jenkinsfile; this file only says which jobs exist and where their Jenkinsfile is.

String owner = 'abdulzaferdevops'

// Pipeline jobs: one repository, branch main, Jenkinsfile at the root, triggered by pushes.
List<Map> pipelines = [
  [name: 'jenkins-static-site-deploy', lab: 'Lab 1: static site, atomic release switch, rollback'],
  [name: 'jenkins-flask-api-pipeline', lab: 'Lab 2: Flask API, lint and test gates, health-checked deploy'],
  [name: 'jenkins-java-app-pipeline',  lab: 'Lab 3: Java API, JUnit and JaCoCo gates, checksum-verified JAR'],
  [name: 'docker-build-push-ocir',     lab: 'Lab 4: multi-stage image, Trivy gate, push to OCIR by digest'],
  [name: 'app-server-podman-deploy',   lab: 'Lab 5: rootless Podman deploy by digest (also triggered by Lab 4)'],
  [name: 'jenkins-shared-library',     lab: 'Lab 6: CI for the ci-labs shared library'],
  [name: 'blue-green-nginx-deploy',    lab: 'Lab 7: blue-green deploy behind nginx'],
  [name: 'jenkins-config-as-code',     lab: 'Lab 9: builds and boot-tests this Jenkins image'],
]

pipelines.each { Map p ->
  String repoUrl = "https://github.com/${owner}/${p.name}"
  pipelineJob(p.name) {
    description("${p.lab}\n${repoUrl}")
    properties {
      githubProjectUrl(repoUrl)
      pipelineTriggers {
        triggers {
          githubPush()
        }
      }
    }
    definition {
      cpsScm {
        scm {
          git {
            remote {
              url("${repoUrl}.git")
            }
            branch('*/main')
          }
        }
        scriptPath('Jenkinsfile')
        lightweight(true)
      }
    }
  }
}

// Lab 8: multibranch job, every pull request is built and reported to GitHub.
multibranchPipelineJob('jenkins-pr-checks-security-gates') {
  description("Lab 8: pull request checks with security gates\nhttps://github.com/${owner}/jenkins-pr-checks-security-gates")
  branchSources {
    branchSource {
      source {
        github {
          id('lab8-github')
          repoOwner(owner)
          repository('jenkins-pr-checks-security-gates')
          repositoryUrl("https://github.com/${owner}/jenkins-pr-checks-security-gates")
          configuredByUrl(true)
          credentialsId('github-pr-checks')
          traits {
            // 1 = exclude branches that are also filed as pull requests
            gitHubBranchDiscovery {
              strategyId(1)
            }
            // 2 = build the current pull request revision (head); no fork discovery at all
            gitHubPullRequestDiscovery {
              strategyId(2)
            }
          }
        }
      }
    }
  }
  factory {
    workflowBranchProjectFactory {
      scriptPath('Jenkinsfile')
    }
  }
  triggers {
    periodicFolderTrigger {
      interval('1d')
    }
  }
  orphanedItemStrategy {
    discardOldItems {
      numToKeep(10)
    }
  }
}
